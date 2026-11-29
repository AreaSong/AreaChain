import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CoreCaptureWriteStage: Equatable { case preparation(CommitRequestRef), publication(CommitRequestRef) }

/// App仅缓存首次准备输入；真正耐久状态直接读写CapturedImportPort，不另存App journal。
@MainActor final class CoreCapturedResourceBridge {
    private var port: any CapturedImportPort
    let library: LibraryID
    private let observeWrite: ((CoreCaptureWriteStage) throws -> Void)?
    private var isRetired = false
    private var drafts: [UUID: [(input: CapturedImportInput, image: CGImage)]] = [:]
    private var protected: Set<CommitRequestRef> = []
    private var encoded: [CommitRequestRef: CaptureEncodedBytes] = [:]
    private(set) var snapshots: [CommitRequestRef: CapturedImportSnapshot] = [:]
    init(port: any CapturedImportPort, library: LibraryID, observeWrite: ((CoreCaptureWriteStage) throws -> Void)? = nil) {
        self.port = port; self.library = library; self.observeWrite = observeWrite
    }

    func retire() {
        isRetired = true
        drafts = [:]; protected = []; encoded = [:]; snapshots = [:]
    }
    func replacePort(_ port: any CapturedImportPort) { if !isRetired { self.port = port } }

    func prepare(_ batch: CoreCapturedBatch, name: String, notes: String = "") async throws -> [CapturedImportSnapshot] {
        try requireActive()
        if drafts[batch.request.id] == nil {
            let now = try Instant(Date())
            drafts[batch.request.id] = try batch.frames.enumerated().map { index, frame in
                let object = ObjectRef(library: library, object: .fresh())
                let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()),
                    name: batch.frames.count == 1 ? name : name + " " + String(index + 1), notes: notes, createdAt: now, modifiedAt: now)
                let input = try CapturedImportInput(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
                    metadata: metadata, version: .init(object: object, contentRevision: .fresh()), filename: "capture.png",
                    mediaType: "image/png", capture: Self.provenance(frame, mode: batch.request.target.mode))
                return (input, frame.image)
            }
        }
        guard let values = drafts[batch.request.id], !values.isEmpty else { throw CoreCaptureError.invalidResult }
        var results: [CapturedImportSnapshot] = []
        for value in values {
            let port = self.port, input = value.input
            let existing = try await Self.io { try port.readCapturedImport(input.reference) }
            try requireActive()
            if let old = existing {
                protected.insert(input.reference)
                try Self.validate(old, input: input); snapshots[input.reference] = old; results.append(old); continue
            }
            if encoded[input.reference] == nil {
                let image = value.image
                let bytes = try await Self.io { try Self.png(image) }
                try requireActive()
                encoded[input.reference] = CaptureEncodedBytes(bytes)
            }
            guard let bytes = encoded[input.reference] else { throw CoreCaptureError.invalidResult }
            protected.insert(input.reference)
            let result = try await Self.io { try port.prepareCapturedImport(input, bytes: bytes) }
            try requireActive()
            switch result {
            case .prepared(let snapshot):
                try Self.validate(snapshot, input: input)
                try observeWrite?(.preparation(input.reference))
                try requireActive()
                snapshots[input.reference] = snapshot; results.append(snapshot)
                encoded.removeValue(forKey: input.reference)
            case .indeterminate(let reference):
                guard reference == input.reference else { throw CoreCaptureError.invalidResult }; throw CoreCaptureError.uncertainPublication
            case .rejected:
                protected.remove(input.reference)
                throw CoreCaptureError.invalidResult
            }
        }
        return results
    }

    func hasDraft(_ batch: UUID) -> Bool { drafts[batch] != nil }
    func hasProtectedPreparation(_ batch: UUID) -> Bool {
        drafts[batch]?.contains { protected.contains($0.input.reference) || snapshots[$0.input.reference] != nil } ?? false
    }
    func preparedSnapshots(_ batch: UUID) -> [CapturedImportSnapshot]? {
        guard let values = drafts[batch] else { return nil }
        let found = values.compactMap { snapshots[$0.input.reference] }
        return found.count == values.count ? found : nil
    }
    func discard(_ batch: UUID) throws {
        try requireActive()
        guard !hasProtectedPreparation(batch) else { throw CoreCaptureError.uncertainPublication }
        for value in drafts.removeValue(forKey: batch) ?? [] { encoded.removeValue(forKey: value.input.reference) }
    }
    func page(after: CommitRequestRef? = nil) async throws -> CapturedImportPage {
        try requireActive()
        let port = self.port
        let page = try await Self.io { try port.listCapturedImports(limit: 200, after: after) }
        try requireActive()
        for item in page.items {
            guard item.reference.library == library else { throw CoreCaptureError.invalidResult }
            snapshots[item.reference] = item
        }
        return page
    }
    func reload() async throws -> [CapturedImportSnapshot] {
        var results: [CapturedImportSnapshot] = [], cursor: CommitRequestRef?, visited: Set<CommitRequestRef> = []
        repeat {
            let value = try await page(after: cursor)
            results += value.items; cursor = value.next
            if let cursor, !visited.insert(cursor).inserted { throw CoreCaptureError.invalidResult }
        } while cursor != nil
        return results
    }
    func publish(_ reference: CommitRequestRef, retry: Bool = true) async throws -> ResourceSnapshot? {
        try requireActive()
        guard reference.library == library else { throw CoreCaptureError.invalidResult }
        let port = self.port
        guard let journal = try await Self.io({ try port.readCapturedImport(reference) }) else { throw CoreCaptureError.unpreparedPublication }
        try requireActive()
        let result: CommitOutcome<ResourceSnapshot>?
        let existing = try await Self.io { try port.resolveCapturedImport(reference) }
        try requireActive()
        if let existing { result = existing }
        else if retry {
            let published = try await Self.io { try port.publishCapturedImport(reference) }
            try requireActive()
            if case .committed = published { try observeWrite?(.publication(reference)) }
            try requireActive()
            result = published
        }
        else { result = nil }
        guard let result else { return nil }
        let saved: ResourceSnapshot
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == reference else { throw CoreCaptureError.invalidResult }; saved = receipt.output
        case .noChange(let receipt):
            guard receipt.request == reference else { throw CoreCaptureError.invalidResult }; saved = receipt.output
        case .indeterminate(let found):
            guard found == reference else { throw CoreCaptureError.invalidResult }; throw CoreCaptureError.uncertainPublication
        case .rejected: throw CoreCaptureError.invalidResult
        }
        guard case .create(let prepared) = journal.request.mutation, saved == prepared else { throw CoreCaptureError.invalidResult }
        snapshots[reference] = try .init(request: journal.request, publication: result)
        return saved
    }

    private func requireActive() throws {
        guard !isRetired else { throw CoreCaptureError.unavailable }
    }

    nonisolated private static func provenance(_ frame: CoreCapturePixels, mode: CoreCaptureMode) throws -> CaptureProvenance {
        let pieces = try frame.pieces.map { piece in
            try CapturePiece(source: .init(kind: piece.isWindow ? .window : .display, nativeID: UInt64(piece.nativeID)),
                coordinateSpace: piece.coordinateSpace,
                sourceRect: .init(x: piece.sourceRect.minX, y: piece.sourceRect.minY, width: piece.sourceRect.width, height: piece.sourceRect.height),
                sourceToOutput: .init(a: piece.transform.a, b: piece.transform.b, c: piece.transform.c, d: piece.transform.d,
                    tx: piece.transform.tx, ty: piece.transform.ty),
                outputRect: .init(x: piece.outputRect.minX, y: piece.outputRect.minY, width: piece.outputRect.width, height: piece.outputRect.height),
                sourceScaleX: piece.sourceScaleX, sourceScaleY: piece.sourceScaleY)
        }
        let kind: CaptureMode
        switch mode {
        case .display: kind = .display
        case .window: kind = .window
        case .region: kind = .region
        }
        return try .init(mode: kind, capturedAt: Instant(frame.capturedAt), pixelWidth: frame.image.width, pixelHeight: frame.image.height,
            pieces: pieces, outputPixelsPerPoint: frame.outputPixelsPerPoint)
    }
    nonisolated private static func png(_ image: CGImage) throws -> Data {
        guard let bytes = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw CoreCaptureError.invalidResult
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CoreCaptureError.invalidResult }; return bytes as Data
    }
    nonisolated private static func validate(_ snapshot: CapturedImportSnapshot, input: CapturedImportInput) throws {
        guard snapshot.reference == input.reference, case .create(let value) = snapshot.request.mutation,
              value.metadata == input.metadata, value.content.reference == input.version, value.content.capture == input.capture,
              value.content.filename == input.filename, value.content.mediaType == input.mediaType else { throw CoreCaptureError.invalidResult }
    }
    nonisolated private static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: body).value
    }
}

private final class CaptureEncodedBytes: ResourceByteSource, @unchecked Sendable {
    private let data: Data
    init(_ data: Data) { self.data = data }
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw CoreCaptureError.invalidResult }
        let count = min(maximumByteCount, 1024 * 1024, data.count - offset)
        return data.subdata(in: offset..<offset + count)
    }
}

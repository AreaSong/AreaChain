import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

enum CaptureExamples {
    final class Source: ResourceByteSource, @unchecked Sendable {
        let data: Data
        let poison: Bool
        private let lock = NSLock()
        private var count = 0
        init(_ text: String = "captured A", poison: Bool = false) { data = Data(text.utf8); self.poison = poison }
        var byteCount: Int { poison ? -1 : data.count }
        var reads: Int { lock.lock(); defer { lock.unlock() }; return count }
        func read(offset: Int, maximumByteCount: Int) throws -> Data {
            lock.lock(); count += 1; lock.unlock()
            guard !poison else { throw ResourceValidation.invalidVersion }
            return data.subdata(in: offset..<min(offset + maximumByteCount, data.count))
        }
    }
    static func provenance() throws -> CaptureProvenance {
        let first = try CapturePiece(source: .init(kind: .display, nativeID: 1), coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: .init(x: 0, y: 0, width: 100, height: 100), sourceToOutput: .init(a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0),
            outputRect: .init(x: 0, y: 0, width: 200, height: 200), sourceScaleX: 1, sourceScaleY: 1)
        let second = try CapturePiece(source: .init(kind: .display, nativeID: 2), coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: .init(x: 0, y: 0, width: 200, height: 200), sourceToOutput: .init(a: 1, b: 0, c: 0, d: 1, tx: 200, ty: 0),
            outputRect: .init(x: 200, y: 0, width: 200, height: 200), sourceScaleX: 2, sourceScaleY: 2)
        return try .init(mode: .region, capturedAt: DomainExamples.instant(10), pixelWidth: 400, pixelHeight: 200,
            pieces: [first, second], outputPixelsPerPoint: 2)
    }
    static func input(index: Int = 0, reference: CommitRequestRef? = nil, name: String = "Screenshot") throws -> CapturedImportInput {
        let object = DomainExamples.numberedObject(60_000 + index), instant = try DomainExamples.instant(20)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: name,
            notes: "user notes", createdAt: instant, modifiedAt: instant)
        return try .init(reference: reference ?? RecordPersistenceExamples.request(object.library), metadata: metadata,
            version: .init(object: object, contentRevision: .fresh()), filename: "capture.png", mediaType: "image/png", capture: provenance())
    }
    static func prepared(_ outcome: CapturedImportPreparation) throws -> CapturedImportSnapshot {
        guard case .prepared(let snapshot) = outcome else { XCTFail("未取得耐久prepared事实"); throw TaskPersistenceError.unavailable }; return snapshot
    }
    static func content(_ snapshot: CapturedImportSnapshot) throws -> ResourceContentVersion {
        guard case .create(let resource) = snapshot.request.mutation else { throw ResourceValidation.invalidVersion }; return resource.content
    }
}

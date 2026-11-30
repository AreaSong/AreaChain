import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreImageEditSaveMode: Equatable { case newVersion, copy }
enum CoreImageEditPublicationFailure: Error, Equatable { case invalidInput, identityMismatch, rejected, uncertain, notPrepared }

struct CoreImageEditSaveOperation: Sendable {
    let reference: CommitRequestRef
    var submission: CoreImageEditSubmission
    let format: ImageOutputEncoding
    let target: ImageEditTarget
    let filename: String
    var editorStamp: CoreResourceCleanDraftStamp? = nil
}

@MainActor enum CoreImageEditSavePreparation {
    static func operation(_ submission: CoreImageEditSubmission, mode: CoreImageEditSaveMode, format: ImageOutputEncoding,
                          name: String?, at now: Date) throws -> CoreImageEditSaveOperation {
        let old = submission.baseline.metadata, instant = try Instant(now)
        guard old.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        let target: ImageEditTarget
        switch mode {
        case .newVersion:
            let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()), name: old.name,
                notes: old.notes, createdAt: old.createdAt, modifiedAt: instant, lifecycleRevision: old.lifecycleRevision)
            target = .updateExisting(baseline: submission.baseline, metadata: metadata,
                version: .init(object: old.reference.object, contentRevision: .fresh()))
        case .copy:
            guard let name else { throw CoreImageEditPublicationFailure.invalidInput }
            let object = ObjectRef(library: old.reference.object.library, object: .fresh())
            let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: name,
                notes: old.notes, createdAt: instant, modifiedAt: instant)
            target = .createCopy(metadata: metadata, version: .init(object: object, contentRevision: .fresh()))
        }
        return .init(reference: .init(library: old.reference.object.library, invocation: .fresh(), request: .fresh()),
            submission: submission, format: format, target: target, filename: "edited." + format.rawValue)
    }
}

/// 缓存只保一次已编码成果；唯一耐久事实由共享port维护，恢复绝不调用renderer或重取current。
@MainActor final class CoreImageEditPublication {
    private var port: any ImageEditPersistencePort
    private var encoded: [CommitRequestRef: (ImageEditPreparationInput, CoreImageEditEncodedOutput)] = [:]
    private let encoder: @Sendable (CoreImageEditOutput, ImageOutputEncoding) throws -> CoreImageEditEncodedOutput
    private var rejectedInputs: [CommitRequestRef: ImageEditPreparationInput] = [:]
    private var headers: [CommitRequestRef: ImageEditPreparationInput] = [:]
    private var encodingTasks: [CommitRequestRef: Task<CoreImageEditEncodedOutput, Error>] = [:]
    private var protected: Set<CommitRequestRef> = []
    private(set) var snapshots: [CommitRequestRef: ImageEditSnapshot] = [:]
    init(port: any ImageEditPersistencePort,
         encoder: @escaping @Sendable (CoreImageEditOutput, ImageOutputEncoding) throws -> CoreImageEditEncodedOutput = {
             try CoreImageEditEncoder().encode($0, format: $1)
         }) { self.port = port; self.encoder = encoder }
    func replacePort(_ port: any ImageEditPersistencePort) { self.port = port }
    func isProtected(_ reference: CommitRequestRef) -> Bool { protected.contains(reference) || snapshots[reference] != nil }
    func prepare(_ operation: CoreImageEditSaveOperation, rendered: CoreImageEditOutput) async throws -> ImageEditSnapshot {
        guard rendered.definition == operation.submission.definition else { throw CoreImageEditPublicationFailure.invalidInput }
        let input = try Self.input(operation, rendered: rendered)
        if let header = headers[operation.reference], header != input { throw CoreImageEditPublicationFailure.identityMismatch }
        let port = self.port
        if let existing = try await Self.io({ try port.readImageEdit(operation.reference) }) {
            guard existing.input == input else {
                rejectedInputs[operation.reference] = input
                throw CoreImageEditPublicationFailure.identityMismatch
            }
            headers[operation.reference] = input; rejectedInputs.removeValue(forKey: operation.reference)
            protected.insert(operation.reference); snapshots[operation.reference] = existing; return existing
        }
        // 首次read让出actor后再次核对，不能让并发错header覆盖已冻结的本机意图。
        if let header = headers[operation.reference], header != input { throw CoreImageEditPublicationFailure.identityMismatch }
        headers[operation.reference] = input; rejectedInputs.removeValue(forKey: operation.reference)
        if encoded[operation.reference] == nil {
            if encodingTasks[operation.reference] == nil {
                let encoder = self.encoder, format = operation.format
                encodingTasks[operation.reference] = Task.detached { try encoder(rendered, format) }
            }
            guard let task = encodingTasks[operation.reference] else { throw CoreImageEditPublicationFailure.invalidInput }
            do {
                let output = try await task.value
                encoded[operation.reference] = (input, output); encodingTasks.removeValue(forKey: operation.reference)
            } catch {
                encodingTasks.removeValue(forKey: operation.reference); throw error
            }
        }
        guard let value = encoded[operation.reference], value.0 == input else { throw CoreImageEditPublicationFailure.invalidInput }
        protected.insert(operation.reference)
        let result = try await Self.io { try port.prepareImageEdit(value.0, bytes: CoreImageEditByteSource(value.1.bytes)) }
        switch result {
        case .prepared(let snapshot):
            guard snapshot.input == value.0 else { throw CoreImageEditPublicationFailure.invalidInput }
            snapshots[operation.reference] = snapshot; return snapshot
        case .indeterminate(let reference):
            guard reference == operation.reference else { throw CoreImageEditPublicationFailure.invalidInput }
            throw CoreImageEditPublicationFailure.uncertain
        case .rejected:
            protected.remove(operation.reference); throw CoreImageEditPublicationFailure.rejected
        }
    }
    static func input(_ operation: CoreImageEditSaveOperation, rendered: CoreImageEditOutput) throws -> ImageEditPreparationInput {
        guard rendered.definition == operation.submission.definition else { throw CoreImageEditPublicationFailure.invalidInput }
        let evidence = try ImageRenderEvidence(originalOrientation: rendered.originalOrientation,
            workingPixelFormat: rendered.workingPixelFormat, actualFontPostScriptNames: rendered.actualFontPostScriptNames,
            rendererIdentifier: "com.areachain.CoreImageEditRenderer", rendererRevision: 1)
        return try .init(reference: operation.reference, definition: operation.submission.definition,
            encoding: operation.format, target: operation.target, filename: operation.filename, renderEvidence: evidence,
            draftStamp: operation.submission.draftStamp, sourceLifecycleRevision: operation.submission.baseline.metadata.lifecycleRevision)
    }
    func publish(_ reference: CommitRequestRef, retry: Bool, expectedInput: ImageEditPreparationInput? = nil) async throws -> ResourceSnapshot? {
        let port = self.port
        guard let journal = try await Self.io({ try port.readImageEdit(reference) }) else { throw CoreImageEditPublicationFailure.notPrepared }
        if let expected = expectedInput ?? rejectedInputs[reference] ?? headers[reference], journal.input != expected {
            throw CoreImageEditPublicationFailure.identityMismatch
        }
        let outcome: CommitOutcome<ResourceSnapshot>?
        if let found = try await Self.io({ try port.resolveImageEdit(reference) }) { outcome = found }
        else if retry { outcome = try await Self.io { try port.publishImageEdit(reference) } }
        else { outcome = nil }
        guard let outcome else { return nil }
        snapshots[reference] = try ImageEditSnapshot(input: journal.input, request: journal.request, publication: outcome)
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): return receipt.output
        case .rejected: throw CoreImageEditPublicationFailure.rejected
        case .indeterminate: throw CoreImageEditPublicationFailure.uncertain
        case .noChange: throw CoreImageEditPublicationFailure.invalidInput
        }
    }
    func page(after: CommitRequestRef? = nil) async throws -> ImageEditPage {
        let port = self.port
        let page = try await Self.io { try port.listImageEdits(limit: 200, after: after) }
        for snapshot in page.items { snapshots[snapshot.reference] = snapshot }
        return page
    }
    func origin(of output: ContentVersionRef) async throws -> ImageEditSnapshot? {
        let port = self.port
        return try await Self.io { try port.readImageEditOutput(output) }
    }
    nonisolated private static func io<T: Sendable>(_ action: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: action).value
    }
}

private final class CoreImageEditByteSource: ResourceByteSource, @unchecked Sendable {
    private let data: Data
    init(_ data: Data) { self.data = data }
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw CoreImageEditPublicationFailure.invalidInput }
        let count = min(maximumByteCount, 1024 * 1024, data.count - offset)
        return data.subdata(in: offset..<(offset + count))
    }
}

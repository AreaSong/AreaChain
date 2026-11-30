import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreResourceCleanDraftStamp: Sendable {
    let object: ObjectRef
    let id: UUID
    let generation: UUID
}

struct CoreResourceSaveOperation: Sendable {
    let object: ObjectRef
    let request: CommitRequestRef
}

struct CoreResourceImportSource: Sendable {
    let id = UUID()
    let filename: String
    let mediaType: String
    let bytes: any ResourceByteSource

    init(_ file: CoreResourceFileSource) {
        filename = file.filename; mediaType = file.mediaType; bytes = file
    }
}

@MainActor @Observable
final class CoreResourceCreateDraft {
    let id = UUID()
    private(set) var generation = UUID()
    var name = "" { didSet { generation = UUID() } }
    var notes = "" { didSet { generation = UUID() } }
    var source: CoreResourceImportSource? { didSet { generation = UUID() } }
    var isDirty: Bool { !name.isEmpty || !notes.isEmpty || source != nil }
}

@MainActor @Observable
final class CoreResourceEditDraft {
    let id = UUID()
    private(set) var generation = UUID()
    private(set) var baseline: ResourceSnapshot
    var name: String { didSet { generation = UUID() } }
    var notes: String { didSet { generation = UUID() } }
    var source: CoreResourceImportSource? { didSet { generation = UUID() } }

    init(_ value: ResourceSnapshot) {
        baseline = value; name = value.metadata.name; notes = value.metadata.notes
    }

    var isDirty: Bool {
        !name.utf8.elementsEqual(baseline.metadata.name.utf8) ||
            !notes.utf8.elementsEqual(baseline.metadata.notes.utf8) || source != nil
    }

    func acknowledge(_ saved: ResourceSnapshot, generation submitted: UUID, sourceID: UUID?) {
        baseline = saved
        if generation == submitted { name = saved.metadata.name; notes = saved.metadata.notes; source = nil }
        else if let sourceID, source?.id == sourceID { source = nil }
    }
}

/// 首次准备冻结身份、时间与来源；stage失败或提交丢回复均复用同一准备值。
struct CoreResourcePrepared: Sendable {
    let reference: CommitRequestRef
    let metadata: ResourceMetadata
    let expectedRevision: ObjectRevision?
    let version: ContentVersionRef
    let source: CoreResourceImportSource?
    let existingContent: ResourceContentVersion?

    func staged(using port: any ResourcePersistencePort) throws -> LocalResourceRequest {
        let content: ResourceContentVersion
        if let source {
            if expectedRevision != nil { try port.requireActiveLifecycle(.init(metadata)) }
            content = try port.stageResource(ResourceStreamStageInput(request: reference, version: version,
                filename: source.filename, mediaType: source.mediaType, source: source.bytes, lifecycleRevision: metadata.lifecycleRevision))
        } else if let existingContent { content = existingContent }
        else { throw CoreResourceFailure.invalidInput }
        guard content.reference == version else { throw CoreResourceFailure.invalidInput }
        let mutation: LocalResourceMutation
        if let expectedRevision { mutation = .edit(.init(metadata: metadata, expectedRevision: expectedRevision, content: content)) }
        else { mutation = try .create(.init(metadata: metadata, content: content)) }
        return .init(reference: reference, mutation: mutation)
    }
}

@MainActor enum CoreResourceRequests {
    static func create(_ draft: CoreResourceCreateDraft, library: LibraryID, at date: Date,
                       protection: ResourceProtection) throws -> CoreResourcePrepared {
        guard protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        guard let source = draft.source else { throw CoreResourceFailure.invalidInput }
        let object = ObjectRef(library: library, object: .fresh()), now = try Instant(date)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()),
            name: draft.name, notes: draft.notes, createdAt: now, modifiedAt: now, protection: protection)
        return .init(reference: request(library), metadata: metadata, expectedRevision: nil,
            version: .init(object: object, contentRevision: .fresh()), source: source, existingContent: nil)
    }

    static func edit(_ draft: CoreResourceEditDraft, at date: Date) throws -> CoreResourcePrepared {
        let old = draft.baseline.metadata
        guard old.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()),
            name: draft.name, notes: draft.notes, createdAt: old.createdAt, modifiedAt: Instant(date), lifecycleRevision: old.lifecycleRevision)
        let version = draft.source == nil ? draft.baseline.content.reference :
            ContentVersionRef(object: old.reference.object, contentRevision: .fresh())
        return .init(reference: request(old.reference.object.library), metadata: metadata,
            expectedRevision: old.reference.revision, version: version, source: draft.source, existingContent: draft.baseline.content)
    }

    private static func request(_ library: LibraryID) -> CommitRequestRef {
        .init(library: library, invocation: .fresh(), request: .fresh())
    }
}

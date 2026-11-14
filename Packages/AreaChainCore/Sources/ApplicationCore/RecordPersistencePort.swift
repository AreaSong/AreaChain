import CoreContracts
import Domain

public struct RecordAggregateSnapshot: Equatable, Sendable {
    public let metadata: RecordMetadata
    public let document: ContentDocument

    public init(metadata: RecordMetadata, document: ContentDocument) throws {
        guard document.owner == DocumentOwner(object: metadata.reference.object, kind: .record) else { throw RecordValidation.invalidOwner }
        try RecordAggregatePreparation.validateContent(title: metadata.title, document: document)
        self.metadata = metadata; self.document = document
    }
}

public struct RecordAggregateEdit: Equatable, Sendable {
    public let metadata: RecordMetadata
    public let expectedRevision: ObjectRevision
    public let documentContext: DocumentEditContext
    public let documentEdits: [DocumentEdit]
    public var reference: ObjectRef { metadata.reference.object }

    public init(metadata: RecordMetadata, expectedRevision: ObjectRevision,
                documentContext: DocumentEditContext, documentEdits: [DocumentEdit]) {
        self.metadata = metadata; self.expectedRevision = expectedRevision
        self.documentContext = documentContext; self.documentEdits = documentEdits
    }
}

public enum LocalRecordMutation: Equatable, Sendable { case create(RecordAggregateSnapshot), edit(RecordAggregateEdit) }

public struct LocalRecordRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: LocalRecordMutation
    public init(reference: CommitRequestRef, mutation: LocalRecordMutation) { self.reference = reference; self.mutation = mutation }
}

public enum RecordTargetLookup: Equatable, Sendable { case reference(ObjectRef), name(String) }

public struct RecordListCursor: Equatable, Sendable {
    public let createdAt: Instant
    public let object: ObjectRef
    public init(createdAt: Instant, object: ObjectRef) { self.createdAt = createdAt; self.object = object }
}

public struct RecordPage: Equatable, Sendable {
    public let items: [RecordAggregateSnapshot]
    public let next: RecordListCursor?
    public init(items: [RecordAggregateSnapshot], next: RecordListCursor?) { self.items = items; self.next = next }
}

/// 普通合成临时库的记录原子组，不宣称私密访问、同步或生产保护已实现。
public protocol RecordPersistencePort: Sendable {
    func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot?
    func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot
    func listRecords(limit: Int, after: RecordListCursor?) throws -> RecordPage
    func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot>
    func resolveRecord(_ request: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>?
}

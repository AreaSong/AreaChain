import CoreContracts
import Domain
import Foundation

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

public enum LocalRecordMutation: Equatable, Sendable {
    case create(RecordAggregateSnapshot), edit(RecordAggregateEdit), contentHistory(RecordContentHistoryEdit)
    case setRecycled(RecordStatusEdit)
}

public struct RecordStatusEdit: Equatable, Sendable {
    public let expected: ObjectRevisionRef
    public let newRevision: ObjectRevision
    public let modifiedAt: Instant
    public let recycled: Bool

    public let effectiveAt: Instant?

    public init(expected: ObjectRevisionRef, newRevision: ObjectRevision, modifiedAt: Instant, recycled: Bool, effectiveAt: Instant? = nil) {
        self.expected = expected; self.newRevision = newRevision; self.modifiedAt = modifiedAt; self.recycled = recycled
        self.effectiveAt = effectiveAt
    }
}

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

public enum RecordDayQueryError: Error, Equatable, Sendable {
    case cursorMismatch, staleCursor
}

/// 同日分页只能沿发出此游标的存储连接继续。
public struct RecordDayListCursor: Equatable, Sendable {
    public let day: CivilDate
    public let position: RecordListCursor
    package let stamp: ListReadStamp

    package init(day: CivilDate, position: RecordListCursor, stamp: ListReadStamp) {
        self.day = day
        self.position = position
        self.stamp = stamp
    }
}

public struct RecordDayPage: Equatable, Sendable {
    public let items: [RecordAggregateSnapshot]
    public let next: RecordDayListCursor?
    public init(items: [RecordAggregateSnapshot], next: RecordDayListCursor?) { self.items = items; self.next = next }
}

/// 普通合成临时库的记录原子组，不宣称私密访问、同步或生产保护已实现。
public protocol RecordPersistencePort: Sendable {
    func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot?
    func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot
    func listRecords(limit: Int, after: RecordListCursor?) throws -> RecordPage
    func listRecords(on day: CivilDate, limit: Int, after: RecordDayListCursor?) throws -> RecordDayPage
    func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot>
    func resolveRecord(_ request: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>?
}

public struct RecycledRecordCursor: Equatable, Sendable {
    package let after: RecordListCursor
    package let stamp: ListReadStamp

    package init(after: RecordListCursor, stamp: ListReadStamp) { self.after = after; self.stamp = stamp }
}

public struct RecycledRecordPage: Equatable, Sendable {
    public let items: [RecordAggregateSnapshot]
    public let next: RecycledRecordCursor?

    package init(items: [RecordAggregateSnapshot], next: RecycledRecordCursor?) { self.items = items; self.next = next }
}

/// 回收范围仅供显式检查和恢复选择。普通记录端口始终读取活动内容。
public protocol RecordRecyclingPort: Sendable {
    func readRecycledRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot
    func listRecycledRecords(limit: Int, after: RecycledRecordCursor?) throws -> RecycledRecordPage
}

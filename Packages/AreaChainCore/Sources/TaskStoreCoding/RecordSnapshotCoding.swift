import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 普通合成临时库的记录编码；含正文，不是安全封装、普通日志或同步格式。
package enum RecordSnapshotCoding {
    package static func encode(_ value: RecordMetadata) throws -> Data { try canonical(StoredRecordMetadata(value)) }
    package static func encode(_ value: RecordAggregateSnapshot) throws -> Data { try canonical(StoredRecordAggregate(value)) }
    package static func encode(_ value: LocalRecordRequest) throws -> Data { try canonical(StoredRecordRequest(value)) }
    package static func metadata(from data: Data) throws -> RecordMetadata {
        let value = try StoreCoding.decode(StoredRecordMetadata.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func snapshot(from data: Data) throws -> RecordAggregateSnapshot {
        let value = try StoreCoding.decode(StoredRecordAggregate.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func request(from data: Data) throws -> LocalRecordRequest {
        let value = try StoreCoding.decode(StoredRecordRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredRecordMetadata: Codable {
    let format: Int
    let library: String
    let object: String
    let revision: String
    let title: String?
    let year: Int
    let month: Int
    let day: Int
    let created: Double
    let modified: Double
    let protection: String
    let recycled: Bool?
    init(_ value: RecordMetadata) {
        format = 1; library = value.reference.object.library.rawValue.uuidString; object = value.reference.object.object.rawValue.uuidString
        revision = value.reference.revision.rawValue.uuidString; title = value.title
        year = value.day.year; month = value.day.month; day = value.day.day
        created = value.createdAt.value.timeIntervalSinceReferenceDate; modified = value.modifiedAt.value.timeIntervalSinceReferenceDate
        protection = value.protection.rawValue
        recycled = value.isRecycled ? true : nil
    }
    func value() throws -> RecordMetadata {
        guard format == 1, let protection = RecordProtection(rawValue: protection) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(object: StoreCoding.object(library: library, object: object),
            revision: .init(rawValue: StoreCoding.uuid(revision))), title: title, day: CivilDate(year: year, month: month, day: day),
            createdAt: Instant(Date(timeIntervalSinceReferenceDate: created)), modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)),
            protection: protection, isRecycled: recycled ?? false)
    }
}

private struct StoredRecordAggregate: Codable {
    let metadata: StoredRecordMetadata
    let document: StoredDocument
    init(_ value: RecordAggregateSnapshot) { metadata = StoredRecordMetadata(value.metadata); document = StoredDocument(value.document) }
    func value() throws -> RecordAggregateSnapshot { try .init(metadata: metadata.value(), document: document.value()) }
}

private struct StoredRecordRequest: Codable {
    let format: Int
    let library: String
    let invocation: String
    let request: String
    let mutation: StoredRecordMutation
    init(_ value: LocalRecordRequest) {
        mutation = StoredRecordMutation(value.mutation)
        format = mutation.requestFormat; library = value.reference.library.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString; request = value.reference.request.rawValue.uuidString
    }
    func value() throws -> LocalRecordRequest {
        guard format == mutation.requestFormat else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)),
            invocation: .init(rawValue: StoreCoding.uuid(invocation)), request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value())
    }
}

private enum StoredRecordMutation: Codable {
    case create(StoredRecordAggregate), edit(StoredRecordEdit)
    case contentHistory(StoredRecordHistory)
    case setRecycled(StoredRecordLifecycle)

    var requestFormat: Int {
        if case .contentHistory = self { return 2 }
        if case .setRecycled(let edit) = self { return edit.effectiveAt == nil ? 3 : 4 }
        return 1
    }
    init(_ value: LocalRecordMutation) {
        switch value {
        case .create(let value): self = .create(StoredRecordAggregate(value))
        case .edit(let value): self = .edit(StoredRecordEdit(value))
        case .contentHistory(let value): self = .contentHistory(StoredRecordHistory(value))
        case .setRecycled(let value): self = .setRecycled(StoredRecordLifecycle(value))
        }
    }
    func value() throws -> LocalRecordMutation {
        switch self {
        case .create(let value): return try .create(value.value())
        case .edit(let value): return try .edit(value.value())
        case .contentHistory(let value): return try .contentHistory(value.value())
        case .setRecycled(let value): return try .setRecycled(value.value())
        }
    }
}

private struct StoredRecordLifecycle: Codable {
    let library: String, object: String, expected: String, proposed: String
    let modified: Double
    let recycled: Bool
    let effectiveAt: Double?

    init(_ edit: RecordStatusEdit) {
        let target = edit.expected.object
        library = target.library.rawValue.uuidString; object = target.object.rawValue.uuidString
        expected = edit.expected.revision.rawValue.uuidString; proposed = edit.newRevision.rawValue.uuidString
        modified = edit.modifiedAt.value.timeIntervalSinceReferenceDate; recycled = edit.recycled
        effectiveAt = edit.effectiveAt?.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> RecordStatusEdit {
        try .init(expected: .init(object: StoreCoding.object(library: library, object: object), revision: .init(validating: expected)),
            newRevision: .init(validating: proposed), modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)), recycled: recycled,
            effectiveAt: effectiveAt.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) })
    }
}
private struct StoredRecordHistory: Codable {
    let metadata: StoredRecordMetadata
    let expected: String
    let document: StoredDocumentHistory

    init(_ edit: RecordContentHistoryEdit) {
        metadata = .init(edit.metadata); expected = edit.expectedRevision.rawValue.uuidString; document = .init(edit.document)
    }

    func value() throws -> RecordContentHistoryEdit {
        try .init(metadata: metadata.value(), expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), document: document.value())
    }
}

private struct StoredRecordEdit: Codable {
    let metadata: StoredRecordMetadata
    let expected: String
    let ownerLibrary: String
    let ownerObject: String
    let ownerKind: String
    let expectedContent: String
    let newContent: String
    let edits: [StoredDocumentEdit]
    init(_ value: RecordAggregateEdit) {
        metadata = StoredRecordMetadata(value.metadata); expected = value.expectedRevision.rawValue.uuidString
        let context = value.documentContext
        ownerLibrary = context.owner.object.library.rawValue.uuidString; ownerObject = context.owner.object.object.rawValue.uuidString
        ownerKind = context.owner.kind == .record ? "record" : "taskDescription"
        expectedContent = context.expectedRevision.rawValue.uuidString; newContent = context.newRevision.rawValue.uuidString
        edits = value.documentEdits.map(StoredDocumentEdit.init)
    }
    func value() throws -> RecordAggregateEdit {
        guard ["record", "taskDescription"].contains(ownerKind) else { throw TaskPersistenceError.corruptRecord }
        return try .init(metadata: metadata.value(), expectedRevision: .init(rawValue: StoreCoding.uuid(expected)),
            documentContext: .init(owner: .init(object: StoreCoding.object(library: ownerLibrary, object: ownerObject),
                kind: ownerKind == "record" ? .record : .taskDescription), expectedRevision: .init(rawValue: StoreCoding.uuid(expectedContent)),
                newRevision: .init(rawValue: StoreCoding.uuid(newContent))), documentEdits: edits.map { try $0.value() })
    }
}

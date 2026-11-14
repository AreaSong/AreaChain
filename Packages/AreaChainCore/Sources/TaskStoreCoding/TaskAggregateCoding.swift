import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 仅用于临时合成库；载荷含正文，不得作为普通日志或生产保护格式。
package enum TaskAggregateCoding {
    package static func encode(_ request: LocalTaskRequest) throws -> Data { try canonical(StoredLocalTaskRequest(request)) }
    package static func request(from data: Data) throws -> LocalTaskRequest {
        let value = try StoreCoding.decode(StoredLocalTaskRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    package static func encode(_ snapshot: TaskAggregateSnapshot) throws -> Data { try canonical(StoredTaskAggregate(snapshot)) }
    package static func snapshot(from data: Data) throws -> TaskAggregateSnapshot {
        let value = try StoreCoding.decode(StoredTaskAggregate.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredTaskAggregate: Codable {
    let definition: StoredDefinition
    let occurrence: StoredOccurrence
    let document: StoredDocument
    init(_ value: TaskAggregateSnapshot) {
        definition = StoredDefinition(value.definition); occurrence = StoredOccurrence(value.occurrence); document = StoredDocument(value.document)
    }
    func value() throws -> TaskAggregateSnapshot {
        try .init(definition: definition.value(), occurrence: occurrence.value(), document: document.value())
    }
}

private struct StoredLocalTaskRequest: Codable {
    let format: Int
    let library: String
    let invocation: String
    let request: String
    let mutation: StoredTaskMutation
    init(_ value: LocalTaskRequest) {
        format = 1; library = value.reference.library.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString; request = value.reference.request.rawValue.uuidString
        mutation = StoredTaskMutation(value.mutation)
    }
    func value() throws -> LocalTaskRequest {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)),
            invocation: .init(rawValue: StoreCoding.uuid(invocation)), request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value())
    }
}

private struct StoredOccurrenceReference: Codable {
    let library: String
    let task: String
    let occurrence: String
    init(_ value: OccurrenceRef) {
        library = value.task.library.rawValue.uuidString; task = value.task.object.rawValue.uuidString
        occurrence = value.occurrence.rawValue.uuidString
    }
    func value() throws -> OccurrenceRef {
        try .init(task: StoreCoding.object(library: library, object: task), occurrence: .init(rawValue: StoreCoding.uuid(occurrence)))
    }
}

private enum StoredTaskMutation: Codable {
    case create(StoredTaskAggregate), edit(StoredAggregateEdit), state(StoredAggregateState)
    init(_ value: LocalTaskMutation) {
        switch value {
        case .create(let item): self = .create(StoredTaskAggregate(item))
        case .edit(let item): self = .edit(StoredAggregateEdit(item))
        case .state(let item): self = .state(StoredAggregateState(item))
        }
    }
    func value() throws -> LocalTaskMutation {
        switch self {
        case .create(let item): return try .create(item.value())
        case .edit(let item): return try .edit(item.value())
        case .state(let item): return try .state(item.value())
        }
    }
}

private struct StoredAggregateEdit: Codable {
    let target: StoredOccurrenceReference
    let title: String
    let expectedDefinition: String
    let newDefinition: String
    let ownerLibrary: String
    let ownerObject: String
    let ownerKind: String
    let expectedContent: String
    let newContent: String
    let edits: [StoredDocumentEdit]
    init(_ value: TaskAggregateEdit) {
        target = StoredOccurrenceReference(value.reference); title = value.title
        expectedDefinition = value.expectedDefinition.rawValue.uuidString; newDefinition = value.newDefinition.rawValue.uuidString
        ownerLibrary = value.documentContext.owner.object.library.rawValue.uuidString
        ownerObject = value.documentContext.owner.object.object.rawValue.uuidString
        ownerKind = value.documentContext.owner.kind == .taskDescription ? "taskDescription" : "record"
        expectedContent = value.documentContext.expectedRevision.rawValue.uuidString; newContent = value.documentContext.newRevision.rawValue.uuidString
        edits = value.documentEdits.map(StoredDocumentEdit.init)
    }
    func value() throws -> TaskAggregateEdit {
        guard ["taskDescription", "record"].contains(ownerKind) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: target.value(), title: title,
            expectedDefinition: .init(rawValue: StoreCoding.uuid(expectedDefinition)), newDefinition: .init(rawValue: StoreCoding.uuid(newDefinition)),
            documentContext: .init(owner: .init(object: StoreCoding.object(library: ownerLibrary, object: ownerObject),
                kind: ownerKind == "taskDescription" ? .taskDescription : .record),
                expectedRevision: .init(rawValue: StoreCoding.uuid(expectedContent)), newRevision: .init(rawValue: StoreCoding.uuid(newContent))),
            documentEdits: edits.map { try $0.value() })
    }
}

private struct StoredAggregateState: Codable {
    let target: StoredOccurrenceReference
    let command: String
    let expected: String
    let new: String
    let occurred: Double?
    let recorded: Double
    let source: String
    init(_ value: TaskAggregateStateEdit) {
        target = StoredOccurrenceReference(value.reference)
        switch value.command {
        case .complete: command = "complete"
        case .reopen: command = "reopen"
        case .start: command = "start"
        case .skip: command = "skip"
        case .cancel: command = "cancel"
        }
        expected = value.context.expectedRevision.rawValue.uuidString; new = value.context.newRevision.rawValue.uuidString
        if case .known(let instant) = value.fact.occurredAt { occurred = instant.value.timeIntervalSinceReferenceDate } else { occurred = nil }
        recorded = value.fact.recordedAt.value.timeIntervalSinceReferenceDate; source = value.fact.source == .user ? "user" : "imported"
    }
    func value() throws -> TaskAggregateStateEdit {
        let action: OccurrenceCommand
        switch command {
        case "complete": action = .complete
        case "reopen": action = .reopen
        case "start": action = .start
        case "skip": action = .skip
        case "cancel": action = .cancel
        default: throw TaskPersistenceError.corruptRecord
        }
        guard ["user", "imported"].contains(source) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: target.value(), command: action,
            context: .init(expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), newRevision: .init(rawValue: StoreCoding.uuid(new))),
            fact: .init(occurredAt: occurred.map { .known(try Instant(Date(timeIntervalSinceReferenceDate: $0))) } ?? .unknown,
                        recordedAt: Instant(Date(timeIntervalSinceReferenceDate: recorded)), source: source == "user" ? .user : .imported))
    }
}

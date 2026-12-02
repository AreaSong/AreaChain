import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum TaskGroupCoding {
    package static func encode(_ request: TaskGroupRequest) throws -> Data {
        guard request.proposal.fact.source == .user else { throw TaskGroupFailure.invalidRequest }
        return try canonical(GroupInput(request))
    }
    package static func request(from data: Data) throws -> TaskGroupRequest {
        let result = try StoreCoding.decode(GroupInput.self, from: data).value()
        guard try encode(result) == data else { throw TaskPersistenceError.corruptRecord }
        return result
    }

    package static func encode(_ value: TaskGroupResult) throws -> Data { try canonical(GroupOutput(value)) }
    package static func result(from data: Data) throws -> TaskGroupResult {
        let result = try StoreCoding.decode(GroupOutput.self, from: data).value()
        guard try encode(result) == data else { throw TaskPersistenceError.corruptRecord }
        return result
    }

    package static func encodeBaselines(_ values: [TaskAggregateSnapshot]) throws -> Data {
        try canonical(values.map(TaskAggregateCoding.encode))
    }

    package static func baselines(from data: Data) throws -> [TaskAggregateSnapshot] {
        let decoded = try StoreCoding.decode([Data].self, from: data).map(TaskAggregateCoding.snapshot(from:))
        guard try encodeBaselines(decoded) == data else { throw TaskPersistenceError.corruptRecord }
        return decoded
    }

    package static func encodePrimitive(_ value: TaskOccurrence) throws -> Data { try canonical(StoredOccurrence(value)) }
    package static func primitive(from data: Data) throws -> TaskOccurrence {
        let value = try StoreCoding.decode(StoredOccurrence.self, from: data).value()
        guard try encodePrimitive(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encodePrimitiveDefinition(_ value: TaskDefinition) throws -> Data {
        try canonical(StoredDefinition(value))
    }

    package static func primitiveDefinition(from data: Data) throws -> TaskDefinition {
        let value = try StoreCoding.decode(StoredDefinition.self, from: data).value()
        guard try encodePrimitiveDefinition(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

struct StoredGroupRef: Codable {
    let library: String, object: String, occurrence: String

    init(_ reference: OccurrenceRef) {
        library = reference.task.library.rawValue.uuidString
        object = reference.task.object.rawValue.uuidString
        occurrence = reference.occurrence.rawValue.uuidString
    }

    func value() throws -> OccurrenceRef {
        try .init(task: StoreCoding.object(library: library, object: object), occurrence: .init(rawValue: StoreCoding.uuid(occurrence)))
    }
}

struct StoredGroupEdit: Codable {
    let target: StoredGroupRef
    let revision: String

    init(_ edit: GroupCompletionEdit) {
        target = .init(edit.target); revision = edit.newRevision.rawValue.uuidString
    }

    func value() throws -> GroupCompletionEdit {
        try .init(target: target.value(), newRevision: .init(validating: revision))
    }
}

private struct GroupInput: Codable {
    let version: Int, invocation: String, request: String, graph: String
    let root: StoredGroupRef, nodes: [StoredGroupNode], edits: [StoredGroupEdit]
    let occurred: Double?, recorded: Double

    init(_ input: TaskGroupRequest) {
        version = 1
        invocation = input.reference.invocation.rawValue.uuidString; request = input.reference.request.rawValue.uuidString
        graph = input.snapshot.graphRevision.rawValue.uuidString
        root = .init(input.snapshot.root); nodes = input.snapshot.nodes.map(StoredGroupNode.init)
        edits = input.proposal.edits.map(StoredGroupEdit.init)
        if case .known(let at) = input.proposal.fact.occurredAt { occurred = at.value.timeIntervalSinceReferenceDate }
        else { occurred = nil }
        recorded = input.proposal.fact.recordedAt.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> TaskGroupRequest {
        guard version == 1 else { throw TaskPersistenceError.corruptRecord }
        let reference = try root.value()
        let snapshot = try TaskGroupSnapshot(root: reference, graphRevision: .init(validating: graph),
            nodes: nodes.map { try $0.value(library: root.library) })
        let time = try occurred.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) }
        let fact = try OccurrenceFactInput(occurredAt: time.map(FactTime.known) ?? .unknown,
            recordedAt: .init(Date(timeIntervalSinceReferenceDate: recorded)), source: .user)
        return try .init(reference: .init(library: reference.task.library, invocation: .init(validating: invocation),
            request: .init(validating: request)), snapshot: snapshot, proposal: .init(edits: edits.map { try $0.value() }, fact: fact))
    }
}

private struct StoredGroupNode: Codable {
    let occurrence: StoredOccurrence, parent: String?, lifecycle: StoredGroupLifecycle?

    init(_ node: TaskGroupNode) {
        occurrence = .init(node.occurrence); parent = node.parent?.object.rawValue.uuidString
        lifecycle = node.lifecycle.map(StoredGroupLifecycle.init)
    }

    func value(library: String) throws -> TaskGroupNode {
        try .init(occurrence: occurrence.value(), parent: parent.map { try StoreCoding.object(library: library, object: $0) },
            lifecycle: lifecycle.map { try $0.value() })
    }
}

struct StoredGroupLifecycle: Codable {
    let revision: String, recycled: Bool, at: Double

    init(_ value: TaskDefinition.Lifecycle) {
        revision = value.revision.rawValue.uuidString; recycled = value.isRecycled; at = value.effectiveAt.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> TaskDefinition.Lifecycle {
        try .init(revision: .init(validating: revision), isRecycled: recycled, effectiveAt: .init(Date(timeIntervalSinceReferenceDate: at)))
    }
}

private struct GroupOutput: Codable {
    let root: StoredGroupRef, changed: [Data], retained: [StoredOccurrence]

    init(_ value: TaskGroupResult) throws {
        root = .init(value.root); changed = try value.changed.map(TaskAggregateCoding.encode)
        retained = value.retained.map(StoredOccurrence.init)
    }

    func value() throws -> TaskGroupResult {
        try .init(root: root.value(), changed: changed.map(TaskAggregateCoding.snapshot(from:)), retained: retained.map { try $0.value() })
    }
}

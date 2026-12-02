import ApplicationCore
import CoreContracts
import Domain
import Foundation

package extension TaskGroupCoding {
    static func encode(_ command: TaskGroupHistoryCommand) throws -> Data { try canonical(StoredGroupControl(command)) }

    static func history(from data: Data) throws -> TaskGroupHistoryCommand {
        let value = try StoreCoding.decode(StoredGroupControl.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
}

private struct StoredGroupControl: Codable {
    let version: Int
    let library: String, invocation: String, request: String, direction: String, root: String
    let head: Int64, source: Int64, time: Double
    let members: [StoredHistoryMember], edits: [StoredGroupEdit]

    init(_ value: TaskGroupHistoryCommand) {
        version = 1
        library = value.reference.library.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
        direction = value.direction.rawValue
        root = value.candidate.root.object.rawValue.uuidString
        head = value.candidate.head; source = value.candidate.source
        time = value.time.value.timeIntervalSinceReferenceDate
        members = value.candidate.members.map(StoredHistoryMember.init)
        edits = value.edits.map(StoredGroupEdit.init)
    }

    func value() throws -> TaskGroupHistoryCommand {
        guard version == 1, head >= source, source > 0, let operation = BusinessHistoryDirection(rawValue: direction) else {
            throw TaskPersistenceError.corruptRecord
        }
        let object = try StoreCoding.object(library: library, object: root)
        let candidate = try TaskGroupHistoryCandidate(head: head, source: source, root: object, members: members.map { try $0.value() })
        return try .init(reference: .init(library: object.library, invocation: .init(validating: invocation),
            request: .init(validating: request)), direction: operation, candidate: candidate, edits: edits.map { try $0.value() },
            time: .init(Date(timeIntervalSinceReferenceDate: time)))
    }
}

private struct StoredHistoryMember: Codable {
    let occurrence: StoredGroupRef
    let revision: String
    let lifecycle: String?

    init(_ value: TaskGroupHistoryMember) {
        occurrence = .init(value.current.occurrence)
        revision = value.current.revision.rawValue.uuidString
        lifecycle = value.lifecycle?.rawValue.uuidString
    }

    func value() throws -> TaskGroupHistoryMember {
        try .init(current: .init(occurrence: occurrence.value(), revision: .init(validating: revision)),
            lifecycle: lifecycle.map { try .init(validating: $0) })
    }
}

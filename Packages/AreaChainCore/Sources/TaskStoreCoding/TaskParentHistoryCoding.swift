import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum TaskParentHistoryCoding {
    package static func encode(_ value: TaskParentHistoryCommand) throws -> Data {
        let target = value.candidate
        let library = value.reference.library
        guard target.sourceRequest.library == library, target.assignment.child.library == library,
              target.assignment.parent.map({ $0.library == library }) ?? true,
              target.destination.map({ $0.library == library }) ?? true else {
            throw TaskPersistenceError.wrongLibrary
        }
        return try TaskGroupCoding.canonical(Input(value))
    }

    package static func command(from data: Data) throws -> TaskParentHistoryCommand {
        let command = try StoreCoding.decode(Input.self, from: data).value()
        guard try encode(command) == data else { throw TaskPersistenceError.corruptRecord }
        return command
    }
}

private struct Input: Codable {
    let version: Int
    let reference: StoredParentHistoryRequest, sourceRequest: StoredParentHistoryRequest
    let sourceCommit: String
    let direction: String
    let head: Int64, source: Int64
    let assignment: Data, destination: String?
    let childLifecycle: StoredGroupLifecycle?, parentLifecycle: StoredGroupLifecycle?, destinationLifecycle: StoredGroupLifecycle?
    let revision: String, time: Double

    init(_ value: TaskParentHistoryCommand) throws {
        let target = value.candidate
        version = 1; reference = .init(value.reference); sourceRequest = .init(target.sourceRequest)
        sourceCommit = target.sourceCommit.rawValue.uuidString; direction = value.direction.rawValue
        head = target.head; source = target.source; assignment = try TaskParentCoding.encode(target.assignment)
        destination = target.destination?.object.rawValue.uuidString
        childLifecycle = target.childLifecycle.map(StoredGroupLifecycle.init)
        parentLifecycle = target.parentLifecycle.map(StoredGroupLifecycle.init)
        destinationLifecycle = target.destinationLifecycle.map(StoredGroupLifecycle.init)
        revision = value.newGraphRevision.rawValue.uuidString; time = value.time.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> TaskParentHistoryCommand {
        guard version == 1, source > 0, head >= source,
              let direction = BusinessHistoryDirection(rawValue: direction) else { throw TaskPersistenceError.corruptRecord }
        let current = try TaskParentCoding.assignment(from: assignment)
        let library = current.child.library, key = library.rawValue.uuidString
        let target = try TaskParentHistoryCandidate(head: head, source: source, sourceRequest: sourceRequest.value(library),
            sourceCommit: .init(validating: sourceCommit), assignment: current,
            destination: destination.map { try StoreCoding.object(library: key, object: $0) },
            childLifecycle: childLifecycle.map { try $0.value() }, parentLifecycle: parentLifecycle.map { try $0.value() },
            destinationLifecycle: destinationLifecycle.map { try $0.value() })
        return try .init(reference: reference.value(library), direction: direction, candidate: target,
                         newGraphRevision: .init(validating: revision), time: .init(Date(timeIntervalSinceReferenceDate: time)))
    }
}

private struct StoredParentHistoryRequest: Codable {
    let invocation: String, request: String

    init(_ ref: CommitRequestRef) {
        invocation = ref.invocation.rawValue.uuidString; request = ref.request.rawValue.uuidString
    }

    func value(_ library: LibraryID) throws -> CommitRequestRef {
        try .init(library: library, invocation: .init(validating: invocation), request: .init(validating: request))
    }
}

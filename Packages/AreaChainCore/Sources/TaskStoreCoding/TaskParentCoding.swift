import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum TaskParentCoding {
    package static func encode(_ value: TaskParentRequest) throws -> Data {
        try canonical(Request(format: 1, invocation: value.reference.invocation.rawValue.uuidString,
            request: value.reference.request.rawValue.uuidString,
            assignment: .init(.init(child: value.child, parent: value.parent, revision: value.context.expectedRevision)),
            revision: value.context.newRevision.rawValue.uuidString,
            childLifecycle: value.childLifecycle?.rawValue.uuidString, parentLifecycle: value.parentLifecycle?.rawValue.uuidString))
    }

    package static func encode(_ value: TaskParentAssignment) throws -> Data { try canonical(Assignment(value)) }

    package static func request(from data: Data) throws -> TaskParentRequest {
        let stored = try StoreCoding.decode(Request.self, from: data)
        guard stored.format == 1 else { throw TaskPersistenceError.corruptRecord }
        let assignment = try stored.assignment.value()
        let value = try TaskParentRequest(reference: .init(library: assignment.child.library,
            invocation: .init(rawValue: StoreCoding.uuid(stored.invocation)),
            request: .init(rawValue: StoreCoding.uuid(stored.request))),
            child: assignment.child, parent: assignment.parent,
            context: .init(expectedRevision: assignment.revision, newRevision: .init(rawValue: StoreCoding.uuid(stored.revision))),
            childLifecycle: stored.childLifecycle.map { try .init(validating: $0) },
            parentLifecycle: stored.parentLifecycle.map { try .init(validating: $0) })
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func assignment(from data: Data) throws -> TaskParentAssignment {
        let value = try StoreCoding.decode(Assignment.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct Request: Codable {
    let format: Int
    let invocation: String, request: String
    let assignment: Assignment
    let revision: String
    let childLifecycle: String?
    let parentLifecycle: String?
}

private struct Assignment: Codable {
    let library: String, child: String, revision: String
    let parent: String?

    init(_ value: TaskParentAssignment) {
        library = value.child.library.rawValue.uuidString
        child = value.child.object.rawValue.uuidString
        revision = value.revision.rawValue.uuidString
        parent = value.parent?.object.rawValue.uuidString
    }

    func value() throws -> TaskParentAssignment {
        let child = try StoreCoding.object(library: library, object: child)
        return try .init(child: child,
            parent: parent.map { try StoreCoding.object(library: library, object: $0) },
            revision: .init(rawValue: StoreCoding.uuid(revision)))
    }
}

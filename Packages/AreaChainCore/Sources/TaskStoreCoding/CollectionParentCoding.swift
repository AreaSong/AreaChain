import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum CollectionParentCoding {
    package static func encode(_ value: CollectionParentRequest) throws -> Data { try canonical(StoredCollectionParentRequest(value)) }
    package static func encode(_ value: CollectionParentAssignment) throws -> Data { try canonical(StoredCollectionAssignment(value)) }

    package static func request(from data: Data) throws -> CollectionParentRequest {
        let value = try StoreCoding.decode(StoredCollectionParentRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func assignment(from data: Data) throws -> CollectionParentAssignment {
        let value = try StoreCoding.decode(StoredCollectionAssignment.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredCollectionParentRequest: Codable {
    let format: Int
    let invocation: String, request: String, expected: String, revision: String
    let child: StoredCollectionEndpoint
    let parent: StoredCollectionEndpoint?

    init(_ value: CollectionParentRequest) {
        format = 1
        invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
        expected = value.context.expectedRevision.rawValue.uuidString
        revision = value.context.newRevision.rawValue.uuidString
        child = .init(value.child)
        parent = value.parent.map(StoredCollectionEndpoint.init)
    }

    func value() throws -> CollectionParentRequest {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        let source = try child.value()
        return try .init(reference: .init(library: source.object.library, invocation: .init(validating: invocation), request: .init(validating: request)),
            child: source, parent: parent?.value(), context: .init(expectedRevision: .init(validating: expected), newRevision: .init(validating: revision)))
    }
}

private struct StoredCollectionEndpoint: Codable {
    let library: String, object: String, revision: String

    init(_ value: ObjectRevisionRef) {
        library = value.object.library.rawValue.uuidString
        object = value.object.object.rawValue.uuidString
        revision = value.revision.rawValue.uuidString
    }

    func value() throws -> ObjectRevisionRef {
        try .init(object: StoreCoding.object(library: library, object: object), revision: .init(validating: revision))
    }
}

private struct StoredCollectionAssignment: Codable {
    let library: String, child: String, revision: String
    let parent: String?

    init(_ value: CollectionParentAssignment) {
        library = value.child.library.rawValue.uuidString
        child = value.child.object.rawValue.uuidString
        revision = value.revision.rawValue.uuidString
        parent = value.parent?.object.rawValue.uuidString
    }

    func value() throws -> CollectionParentAssignment {
        try .init(child: StoreCoding.object(library: library, object: child),
            parent: parent.map { try StoreCoding.object(library: library, object: $0) }, revision: .init(validating: revision))
    }
}

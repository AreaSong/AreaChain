import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum CollectionSnapshotCoding {
    package static func encode(_ value: CollectionSnapshot) throws -> Data { try canonical(Snapshot(value)) }
    package static func encode(_ value: LocalCollectionRequest) throws -> Data { try canonical(Request(value)) }
    package static func snapshot(from data: Data) throws -> CollectionSnapshot {
        let value = try StoreCoding.decode(Snapshot.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func request(from data: Data) throws -> LocalCollectionRequest {
        let value = try StoreCoding.decode(Request.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func header(from data: Data) throws -> (reference: ObjectRevisionRef, title: String, deleted: Bool) {
        let header = try StoreCoding.decode(StoredCollectionHeader.self, from: data)
        guard [1, 2].contains(header.format), header.protection == CollectionProtection.ordinary.rawValue else {
            throw TaskPersistenceError.corruptRecord
        }
        return try (.init(object: StoreCoding.object(library: header.library, object: header.object),
                          revision: .init(rawValue: StoreCoding.uuid(header.revision))), header.title, header.deleted)
    }
    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return try encoder.encode(value)
    }
}

private struct StoredCollectionHeader: Decodable {
    let format: Int
    let library: String, object: String, revision: String, title: String, protection: String
    let deleted: Bool
}
private struct Snapshot: Codable {
    let format: Int
    let library: String, object: String, revision: String, title: String, protection: String
    let created: Double, modified: Double
    let deleted: Bool
    let members: [Member]?
    let query: Query?
    init(_ value: CollectionSnapshot) {
        format = value.kind == .manual ? 1 : 2
        library = value.reference.object.library.rawValue.uuidString; object = value.reference.object.object.rawValue.uuidString
        revision = value.reference.revision.rawValue.uuidString; title = value.title; protection = value.protection.rawValue
        created = value.createdAt.value.timeIntervalSinceReferenceDate; modified = value.modifiedAt.value.timeIntervalSinceReferenceDate
        deleted = value.isDeleted
        members = value.kind == .manual ? value.members.map(Member.init) : nil
        query = value.query.map(Query.init)
    }
    func value() throws -> CollectionSnapshot {
        guard let protection = CollectionProtection(rawValue: protection) else { throw TaskPersistenceError.corruptRecord }
        let reference = try StoreCoding.object(library: library, object: object)
        let contents: CollectionContents
        switch (format, members, query) {
        case (1, let members?, nil): contents = try .manual(members.map { try $0.value() })
        case (2, nil, let query?): contents = try .smart(query.value(library: reference.library))
        default: throw TaskPersistenceError.corruptRecord
        }
        return try .init(reference: .init(object: reference,
            revision: .init(rawValue: StoreCoding.uuid(revision))), title: title,
            createdAt: Instant(Date(timeIntervalSinceReferenceDate: created)), modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)),
            protection: protection, isDeleted: deleted, contents: contents)
    }
}

private struct Query: Codable {
    let text: String
    let locale: String
    let types: [String]
    let tags: [String]

    init(_ value: ContentSearchQuery) {
        text = value.text; locale = value.localeIdentifier
        types = (value.types ?? []).map(\.rawValue).sorted()
        tags = value.directTags.map { $0.object.rawValue.uuidString }.sorted()
    }

    func value(library: LibraryID) throws -> ContentSearchQuery {
        let kinds = try types.map { raw in
            guard let kind = ContentSearchObjectKind(rawValue: raw) else { throw TaskPersistenceError.corruptRecord }
            return kind
        }
        let tags = try tags.map { ObjectRef(library: library, object: .init(rawValue: try StoreCoding.uuid($0))) }
        return .init(library: library, text: text, localeIdentifier: locale, types: Set(kinds), directTags: Set(tags))
    }
}
private struct Member: Codable {
    let id: String, kind: String, library: String, object: String
    let version: String?
    init(_ value: CollectionMember) {
        id = value.id.rawValue.uuidString; library = value.target.object.library.rawValue.uuidString
        object = value.target.object.object.rawValue.uuidString
        switch value.target {
        case .task: kind = "task"; version = nil
        case .record: kind = "record"; version = nil
        case .bookmark: kind = "bookmark"; version = nil
        case .resource(let reference):
            kind = "resource"; if case .fixed(let value) = reference { version = value.contentRevision.rawValue.uuidString } else { version = nil }
        }
    }
    func value() throws -> CollectionMember {
        let object = try StoreCoding.object(library: library, object: object), target: CollectionMemberTarget
        switch kind {
        case "task": guard version == nil else { throw TaskPersistenceError.corruptRecord }; target = .task(object)
        case "record": guard version == nil else { throw TaskPersistenceError.corruptRecord }; target = .record(object)
        case "bookmark": guard version == nil else { throw TaskPersistenceError.corruptRecord }; target = .bookmark(object)
        case "resource":
            if let version { target = try .resource(.fixed(.init(object: object, contentRevision: .init(rawValue: StoreCoding.uuid(version))))) }
            else { target = .resource(.current(object)) }
        default: throw TaskPersistenceError.corruptRecord
        }
        return try .init(id: .init(rawValue: StoreCoding.uuid(id)), target: target)
    }
}
private struct Request: Codable {
    let format: Int
    let library: String, invocation: String, request: String
    let mutation: Mutation
    init(_ value: LocalCollectionRequest) {
        mutation = .init(value.mutation)
        format = mutation.format; library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
    }
    func value() throws -> LocalCollectionRequest {
        guard format == mutation.format else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value())
    }
}
private enum Mutation: Codable {
    case create(Snapshot), replace(Snapshot, String), delete(String, String, String, String, Double, Double?)
    case restore(String, String, String, String, Double, Double?)

    var format: Int {
        switch self {
        case .create(let snapshot), .replace(let snapshot, _): snapshot.format == 2 ? 3 : 1
        case .delete(_, _, _, _, _, let time), .restore(_, _, _, _, _, let time): time == nil ? 1 : 2
        }
    }
    init(_ value: LocalCollectionMutation) {
        switch value {
        case .create(let value): self = .create(.init(value))
        case .replace(let value, let expected): self = .replace(.init(value), expected.rawValue.uuidString)
        case .delete(let value): self = .delete(value.object.library.rawValue.uuidString, value.object.object.rawValue.uuidString,
            value.expectedRevision.rawValue.uuidString, value.newRevision.rawValue.uuidString, value.modifiedAt.value.timeIntervalSinceReferenceDate,
            value.effectiveAt?.value.timeIntervalSinceReferenceDate)
        case .restore(let value): self = .restore(value.object.library.rawValue.uuidString, value.object.object.rawValue.uuidString,
            value.expectedRevision.rawValue.uuidString, value.newRevision.rawValue.uuidString, value.modifiedAt.value.timeIntervalSinceReferenceDate,
            value.effectiveAt?.value.timeIntervalSinceReferenceDate)
        }
    }
    func value() throws -> LocalCollectionMutation {
        switch self {
        case .create(let value): return try .create(value.value())
        case .replace(let value, let expected): return try .replace(value.value(), expectedRevision: .init(rawValue: StoreCoding.uuid(expected)))
        case .delete(let library, let object, let expected, let revision, let modified, let effectiveAt):
            return try .delete(.init(object: StoreCoding.object(library: library, object: object),
                expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), newRevision: .init(rawValue: StoreCoding.uuid(revision)),
                modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)),
                effectiveAt: effectiveAt.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) }))
        case .restore(let library, let object, let expected, let revision, let modified, let effectiveAt):
            return try .restore(.init(object: StoreCoding.object(library: library, object: object),
                expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), newRevision: .init(rawValue: StoreCoding.uuid(revision)),
                modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)),
                effectiveAt: effectiveAt.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) }))
        }
    }
}

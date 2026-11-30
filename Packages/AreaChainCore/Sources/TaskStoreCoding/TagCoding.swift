import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum TagCoding {
    package static func encode(_ request: LocalTagRequest) throws -> Data { try canonical(StoredTagRequest(request)) }
    package static func encode(_ value: TagStoredValue) throws -> Data { try canonical(StoredTagValue(value)) }
    package static func request(from data: Data) throws -> LocalTagRequest {
        let value = try StoreCoding.decode(StoredTagRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    package static func value(from data: Data) throws -> TagStoredValue {
        let value = try StoreCoding.decode(StoredTagValue.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredTagObject: Codable {
    let library: String
    let object: String
    init(_ value: ObjectRef) { library = value.library.rawValue.uuidString; object = value.object.rawValue.uuidString }
    func value() throws -> ObjectRef {
        try .init(library: .init(rawValue: StoreCoding.uuid(library)), object: .init(rawValue: StoreCoding.uuid(object)))
    }
}

private struct StoredLibraryTag: Codable {
    let object: StoredTagObject
    let revision: String
    let name: String
    let recycled: Bool
    init(_ value: LibraryTag) {
        object = .init(value.reference.object); revision = value.reference.revision.rawValue.uuidString; name = value.name; recycled = value.isRecycled
    }
    func value() throws -> LibraryTag {
        try .init(reference: .init(object: object.value(), revision: .init(rawValue: StoreCoding.uuid(revision))), name: name, isRecycled: recycled)
    }
}

private struct StoredTagMembership: Codable {
    let tag: StoredTagObject
    let member: StoredTagObject
    let kind: TagMemberKind
    let id: String
    let revision: String
    let linked: Bool
    init(_ value: TagMembership) {
        tag = .init(value.tag); member = .init(value.member.object); kind = value.member.kind
        id = value.id.rawValue.uuidString; revision = value.revision.rawValue.uuidString; linked = value.isLinked
    }
    func value() throws -> TagMembership {
        try .init(tag: tag.value(), member: .init(object: member.value(), kind: kind),
                  id: .init(rawValue: StoreCoding.uuid(id)), revision: .init(rawValue: StoreCoding.uuid(revision)), isLinked: linked)
    }
}

private struct StoredTagValue: Codable {
    let tag: StoredLibraryTag
    let membership: StoredTagMembership?
    init(_ value: TagStoredValue) {
        tag = .init(value.tag); membership = value.membership.map(StoredTagMembership.init)
    }
    func value() throws -> TagStoredValue { try .init(tag: tag.value(), membership: membership?.value()) }
}

private struct StoredTagRequest: Codable {
    enum Change: Codable {
        case create(StoredLibraryTag)
        case rename(object: StoredTagObject, expected: String, revision: String, name: String)
        case membership(tag: StoredTagObject, tagRevision: String, expected: String?, proposed: StoredTagMembership)
        case lifecycle(object: StoredTagObject, expected: String, revision: String, recycled: Bool, effectiveAt: Double?)
    }
    let format: Int
    let library: String
    let invocation: String
    let request: String
    let change: Change

    init(_ value: LocalTagRequest) {
        library = value.reference.library.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString; request = value.reference.request.rawValue.uuidString
        switch value.mutation {
        case .create(let tag): change = .create(.init(tag))
        case .rename(let edit):
            change = .rename(object: .init(edit.expected.object), expected: edit.expected.revision.rawValue.uuidString,
                revision: edit.newRevision.rawValue.uuidString, name: edit.name)
        case .membership(let edit):
            change = .membership(tag: .init(edit.tag.object), tagRevision: edit.tag.revision.rawValue.uuidString,
                expected: edit.expectedRevision?.rawValue.uuidString, proposed: .init(edit.proposed))
        case .lifecycle(let edit):
            change = .lifecycle(object: .init(edit.expected.object), expected: edit.expected.revision.rawValue.uuidString,
                revision: edit.newRevision.rawValue.uuidString, recycled: edit.isRecycled,
                effectiveAt: edit.effectiveAt?.value.timeIntervalSinceReferenceDate)
        }
        format = Self.format(for: change)
    }

    private static func format(for change: Change) -> Int {
        if case .lifecycle(_, _, _, _, let time) = change, time != nil { return 2 }
        return 1
    }

    func value() throws -> LocalTagRequest {
        guard format == Self.format(for: change) else { throw TaskPersistenceError.corruptRecord }
        let reference = try CommitRequestRef(library: .init(rawValue: StoreCoding.uuid(library)),
            invocation: .init(rawValue: StoreCoding.uuid(invocation)), request: .init(rawValue: StoreCoding.uuid(request)))
        let mutation: TagMutation
        switch change {
        case .create(let tag): mutation = .create(try tag.value())
        case .rename(let object, let expected, let revision, let name):
            mutation = try .rename(.init(expected: .init(object: object.value(), revision: .init(rawValue: StoreCoding.uuid(expected))),
                newRevision: .init(rawValue: StoreCoding.uuid(revision)), name: name))
        case .membership(let tag, let tagRevision, let expected, let proposed):
            mutation = try .membership(.init(tag: .init(object: tag.value(), revision: .init(rawValue: StoreCoding.uuid(tagRevision))),
                expectedRevision: expected.map { try ObjectRevision(rawValue: StoreCoding.uuid($0)) }, proposed: proposed.value()))
        case .lifecycle(let object, let expected, let revision, let recycled, let effectiveAt):
            mutation = try .lifecycle(.init(expected: .init(object: object.value(), revision: .init(rawValue: StoreCoding.uuid(expected))),
                newRevision: .init(rawValue: StoreCoding.uuid(revision)), isRecycled: recycled,
                effectiveAt: effectiveAt.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) }))
        }
        return .init(reference: reference, mutation: mutation)
    }
}

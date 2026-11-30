import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum ResourceSnapshotCoding {
    package static func encode(_ value: ResourceMetadata) throws -> Data { try canonical(Metadata(value)) }
    package static func encode(_ value: ResourceContentVersion) throws -> Data { try canonical(Version(value)) }
    package static func encode(_ value: ResourceSnapshot) throws -> Data { try canonical(Snapshot(value)) }
    package static func encode(_ value: LocalResourceRequest) throws -> Data { try canonical(Request(value)) }
    package static func metadata(from data: Data) throws -> ResourceMetadata {
        let value = try StoreCoding.decode(Metadata.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func version(from data: Data) throws -> ResourceContentVersion {
        let value = try StoreCoding.decode(Version.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func snapshot(from data: Data) throws -> ResourceSnapshot {
        let value = try StoreCoding.decode(Snapshot.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func request(from data: Data) throws -> LocalResourceRequest {
        let value = try StoreCoding.decode(Request.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct Metadata: Codable {
    let library: String, object: String, revision: String, name: String, notes: String, protection: String
    let created: Double, modified: Double
    let recycled: Bool?
    let lifecycle: String?
    init(_ value: ResourceMetadata) {
        library = value.reference.object.library.rawValue.uuidString; object = value.reference.object.object.rawValue.uuidString
        revision = value.reference.revision.rawValue.uuidString; name = value.name; notes = value.notes; protection = value.protection.rawValue
        created = value.createdAt.value.timeIntervalSinceReferenceDate; modified = value.modifiedAt.value.timeIntervalSinceReferenceDate
        recycled = value.isRecycled ? true : nil; lifecycle = value.lifecycleRevision?.rawValue.uuidString
    }
    func value() throws -> ResourceMetadata {
        guard let protection = ResourceProtection(rawValue: protection) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(object: StoreCoding.object(library: library, object: object),
            revision: .init(rawValue: StoreCoding.uuid(revision))), name: name, notes: notes,
            createdAt: Instant(Date(timeIntervalSinceReferenceDate: created)), modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)),
            protection: protection, isRecycled: recycled == true, lifecycleRevision: lifecycle.map { .init(rawValue: try StoreCoding.uuid($0)) })
    }
}
private struct Version: Codable {
    let library: String, object: String, revision: String, filename: String, mediaType: String, digest: String
    let byteCount: Int
    let capture: StoredCaptureProvenance?
    init(_ value: ResourceContentVersion) {
        library = value.reference.object.library.rawValue.uuidString; object = value.reference.object.object.rawValue.uuidString
        revision = value.reference.contentRevision.rawValue.uuidString; filename = value.filename; mediaType = value.mediaType
        digest = value.digest; byteCount = value.byteCount
        capture = value.capture.map(StoredCaptureProvenance.init)
    }
    func value() throws -> ResourceContentVersion {
        try .init(reference: .init(object: StoreCoding.object(library: library, object: object),
            contentRevision: .init(rawValue: StoreCoding.uuid(revision))), filename: filename, mediaType: mediaType, byteCount: byteCount,
            digest: digest, capture: capture?.value())
    }
}
private struct Snapshot: Codable {
    let metadata: Metadata
    let content: Version
    init(_ value: ResourceSnapshot) { metadata = Metadata(value.metadata); content = Version(value.content) }
    func value() throws -> ResourceSnapshot { try .init(metadata: metadata.value(), content: content.value()) }
}
private struct Request: Codable {
    let library: String, invocation: String, request: String
    let mutation: Mutation
    let format: Int?
    init(_ value: LocalResourceRequest) {
        library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString; mutation = Mutation(value.mutation)
        format = mutation.timed ? 2 : nil
    }
    func value() throws -> LocalResourceRequest {
        guard format == (mutation.timed ? 2 : nil) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value())
    }
}
private enum Mutation: Codable {
    case create(Snapshot), edit(Metadata, String, Version), setRecycled(StatusEdit)
    var timed: Bool {
        if case .setRecycled(let edit) = self { return edit.effectiveAt != nil }
        return false
    }
    init(_ value: LocalResourceMutation) {
        switch value {
        case .create(let value): self = .create(Snapshot(value))
        case .edit(let value): self = .edit(Metadata(value.metadata), value.expectedRevision.rawValue.uuidString, Version(value.content))
        case .setRecycled(let value): self = .setRecycled(.init(value))
        }
    }
    func value() throws -> LocalResourceMutation {
        switch self {
        case .create(let value): return try .create(value.value())
        case .setRecycled(let value): return try .setRecycled(value.value())
        case .edit(let metadata, let expected, let version):
            return try .edit(.init(metadata: metadata.value(), expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), content: version.value()))
        }
    }
}

private struct StatusEdit: Codable {
    let library: String, object: String, expected: String, revision: String
    let modified: Double
    let recycled: Bool
    let effectiveAt: Double?

    init(_ value: ResourceStatusEdit) {
        library = value.expected.object.library.rawValue.uuidString
        object = value.expected.object.object.rawValue.uuidString
        expected = value.expected.revision.rawValue.uuidString
        revision = value.newRevision.rawValue.uuidString
        modified = value.modifiedAt.value.timeIntervalSinceReferenceDate
        recycled = value.recycled
        effectiveAt = value.effectiveAt?.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> ResourceStatusEdit {
        try .init(expected: .init(object: StoreCoding.object(library: library, object: object), revision: .init(rawValue: StoreCoding.uuid(expected))),
            newRevision: .init(rawValue: StoreCoding.uuid(revision)), modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)), recycled: recycled,
            effectiveAt: effectiveAt.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) })
    }
}

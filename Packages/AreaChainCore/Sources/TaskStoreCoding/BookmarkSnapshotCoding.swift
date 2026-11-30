import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum BookmarkSnapshotCoding {
    package static func encode(_ value: BookmarkSnapshot) throws -> Data { try canonical(StoredBookmark(value)) }
    package static func encode(_ value: LocalBookmarkRequest) throws -> Data { try canonical(StoredBookmarkRequest(value)) }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    package static func snapshot(from data: Data) throws -> BookmarkSnapshot {
        let value = try StoreCoding.decode(StoredBookmark.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func request(from data: Data) throws -> LocalBookmarkRequest {
        let value = try StoreCoding.decode(StoredBookmarkRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
}

private struct StoredBookmark: Codable {
    let format: Int
    let library: String, object: String, revision: String, url: String, notes: String
    let title: String?
    let created: Double, modified: Double
    let recycled: Bool

    init(_ value: BookmarkSnapshot) {
        format = 1; library = value.reference.object.library.rawValue.uuidString; object = value.reference.object.object.rawValue.uuidString
        revision = value.reference.revision.rawValue.uuidString; url = value.url; title = value.title; notes = value.notes
        created = value.createdAt.value.timeIntervalSinceReferenceDate; modified = value.modifiedAt.value.timeIntervalSinceReferenceDate
        recycled = value.isRecycled
    }

    func value() throws -> BookmarkSnapshot {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(object: StoreCoding.object(library: library, object: object),
            revision: .init(rawValue: StoreCoding.uuid(revision))), url: url, title: title, notes: notes,
            createdAt: Instant(Date(timeIntervalSinceReferenceDate: created)), modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)),
            isRecycled: recycled)
    }
}

private struct StoredBookmarkRequest: Codable {
    let format: Int
    let library: String, invocation: String, request: String
    let mutation: StoredBookmarkMutation

    init(_ value: LocalBookmarkRequest) {
        mutation = .init(value.mutation)
        format = mutation.timed ? 2 : 1; library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
    }

    func value() throws -> LocalBookmarkRequest {
        guard format == (mutation.timed ? 2 : 1) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value())
    }
}

private enum StoredBookmarkMutation: Codable {
    case create(StoredBookmark), replace(StoredBookmark, String), setRecycled(String, String, String, String, Double, Bool, Double?)

    var timed: Bool {
        if case .setRecycled(_, _, _, _, _, _, let time) = self { return time != nil }
        return false
    }

    init(_ value: BookmarkMutation) {
        switch value {
        case .create(let snapshot): self = .create(.init(snapshot))
        case .replace(let snapshot, let expected): self = .replace(.init(snapshot), expected.rawValue.uuidString)
        case .setRecycled(let edit): self = .setRecycled(edit.object.library.rawValue.uuidString, edit.object.object.rawValue.uuidString,
            edit.expected.rawValue.uuidString, edit.revision.rawValue.uuidString, edit.modifiedAt.value.timeIntervalSinceReferenceDate, edit.recycled,
            edit.effectiveAt?.value.timeIntervalSinceReferenceDate)
        }
    }

    func value() throws -> BookmarkMutation {
        switch self {
        case .create(let snapshot): return try .create(snapshot.value())
        case .replace(let snapshot, let expected): return try .replace(snapshot.value(), expected: .init(rawValue: StoreCoding.uuid(expected)))
        case .setRecycled(let library, let object, let expected, let revision, let modified, let recycled, let effectiveAt):
            return try .setRecycled(.init(object: StoreCoding.object(library: library, object: object),
                expected: .init(rawValue: StoreCoding.uuid(expected)), revision: .init(rawValue: StoreCoding.uuid(revision)),
                modifiedAt: Instant(Date(timeIntervalSinceReferenceDate: modified)), recycled: recycled,
                effectiveAt: effectiveAt.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) }))
        }
    }
}

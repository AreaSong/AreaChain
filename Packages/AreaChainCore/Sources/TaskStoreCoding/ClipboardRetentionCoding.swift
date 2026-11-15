import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum ClipboardRetentionCoding {
    package static func encode(_ value: ClipboardRetentionInput) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredClipboardRetention(value))
    }
    package static func input(from data: Data) throws -> ClipboardRetentionInput {
        let value = try StoreCoding.decode(StoredClipboardRetention.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
}
private struct StoredClipboardRetention: Codable {
    let library: String, invocation: String, request: String, observation: String
    let capturedAt: Double
    let representation: String, digest: String
    let byteCount: Int
    let metadata: Data
    let object: String, version: String, filename: String, mediaType: String
    init(_ value: ClipboardRetentionInput) throws {
        library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString; observation = value.observation.id.uuidString
        capturedAt = value.observation.capturedAt.value.timeIntervalSinceReferenceDate
        representation = value.observation.representation; digest = value.observation.digest; byteCount = value.observation.byteCount
        metadata = try ResourceSnapshotCoding.encode(value.metadata)
        object = value.version.object.object.rawValue.uuidString; version = value.version.contentRevision.rawValue.uuidString
        filename = value.filename; mediaType = value.mediaType
    }
    func value() throws -> ClipboardRetentionInput {
        let library = try LibraryID(rawValue: StoreCoding.uuid(library))
        return try .init(reference: .init(library: library, invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))),
            observation: .init(id: StoreCoding.uuid(observation), capturedAt: Instant(Date(timeIntervalSinceReferenceDate: capturedAt)),
                representation: representation, byteCount: byteCount, digest: digest),
            metadata: ResourceSnapshotCoding.metadata(from: metadata),
            version: .init(object: .init(library: library, object: .init(rawValue: StoreCoding.uuid(object))),
                contentRevision: .init(rawValue: StoreCoding.uuid(version))), filename: filename, mediaType: mediaType)
    }
}

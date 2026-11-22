import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum FileImportBatchCoding {
    package static func encode(_ input: FileImportBatchInput) throws -> Data { try encodeValue(StoredBatch(input)) }
    package static func input(from data: Data) throws -> FileImportBatchInput {
        let value = try StoreCoding.decode(StoredBatch.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func encode(_ member: FileImportMember) throws -> Data { try encodeValue(StoredMember(member)) }
    package static func member(from data: Data) throws -> FileImportMember {
        let value = try StoreCoding.decode(StoredMember.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    private static func encodeValue<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}
private struct StoredMember: Codable {
    let id: String, path: String, identity: String
    let request: Data
    init(_ value: FileImportMember) throws {
        id = value.id.uuidString; path = value.source.relativePath; identity = value.source.identity
        request = try ResourceSnapshotCoding.encode(value.request)
    }
    func value() throws -> FileImportMember {
        try .init(id: StoreCoding.uuid(id), source: .init(relativePath: path, identity: identity),
            request: ResourceSnapshotCoding.request(from: request))
    }
}
private struct StoredBatch: Codable {
    let library: String, batch: String, observation: String
    let capturedAt: Double
    let members: [StoredMember]
    let collectionRequest: Data?
    init(_ value: FileImportBatchInput) throws {
        library = value.reference.library.rawValue.uuidString; batch = value.reference.batch.uuidString
        observation = value.observation.uuidString; capturedAt = value.capturedAt.value.timeIntervalSinceReferenceDate
        members = try value.members.map(StoredMember.init)
        collectionRequest = try value.collectionRequest.map(CollectionSnapshotCoding.encode)
    }
    func value() throws -> FileImportBatchInput {
        try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), batch: StoreCoding.uuid(batch)),
            capturedAt: .init(Date(timeIntervalSinceReferenceDate: capturedAt)), members: members.map { try $0.value() },
            observation: StoreCoding.uuid(observation), collectionRequest: collectionRequest.map(CollectionSnapshotCoding.request(from:)))
    }
}

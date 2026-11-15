import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum ClipboardRecordCoding {
    package static func encode(_ value: ClipboardRecordInput) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredClipboardRecord(value))
    }
    package static func input(from data: Data) throws -> ClipboardRecordInput {
        let value = try StoreCoding.decode(StoredClipboardRecord.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
}
private struct StoredClipboardRecord: Codable {
    let observation: String, capturedAt: Double, representation: String, digest: String
    let byteCount: Int
    let source: Data, request: Data
    init(_ value: ClipboardRecordInput) throws {
        observation = value.observation.id.uuidString; capturedAt = value.observation.capturedAt.value.timeIntervalSinceReferenceDate
        representation = value.observation.representation; digest = value.observation.digest; byteCount = value.observation.byteCount
        source = value.sourceBytes; request = try RecordSnapshotCoding.encode(value.request)
    }
    func value() throws -> ClipboardRecordInput {
        try .init(observation: .init(id: StoreCoding.uuid(observation), capturedAt: Instant(Date(timeIntervalSinceReferenceDate: capturedAt)),
            representation: representation, byteCount: byteCount, digest: digest), sourceBytes: source,
            request: RecordSnapshotCoding.request(from: request))
    }
}

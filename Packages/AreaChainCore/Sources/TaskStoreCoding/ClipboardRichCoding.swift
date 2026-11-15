import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum ClipboardRichCoding {
    package static func encode(_ value: ClipboardRichProposal) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredClipboardRich(value))
    }
    package static func proposal(from data: Data) throws -> ClipboardRichProposal {
        let value = try StoreCoding.decode(StoredClipboardRich.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func losses(_ ids: Set<String>) throws -> Data {
        guard ids.allSatisfy(ClipboardRichIssue.validID) else { throw TaskPersistenceError.corruptRecord }
        return try JSONEncoder().encode(ids.sorted())
    }
    package static func losses(from data: Data) throws -> Set<String> {
        let values = try StoreCoding.decode([String].self, from: data), ids = Set(values)
        guard values.count == ids.count, try losses(ids) == data else { throw TaskPersistenceError.corruptRecord }; return ids
    }
}
private struct StoredRichIssue: Codable {
    let id: String, kind: String, detail: String
    let blocking: Bool
    init(_ value: ClipboardRichIssue) { id = value.id; kind = value.kind.rawValue; detail = value.detail; blocking = value.blocking }
    func value() throws -> ClipboardRichIssue {
        guard let kind = ClipboardRichIssueKind(rawValue: kind) else { throw TaskPersistenceError.corruptRecord }
        return .init(id: id, kind: kind, detail: detail, blocking: blocking)
    }
}
private struct StoredClipboardRich: Codable {
    let observation: String, capturedAt: Double, representation: String, digest: String
    let byteCount: Int
    let source: Data, request: Data
    let converter: String, converterVersion: String, encoding: String
    let issues: [StoredRichIssue]
    init(_ value: ClipboardRichProposal) throws {
        observation = value.observation.id.uuidString; capturedAt = value.observation.capturedAt.value.timeIntervalSinceReferenceDate
        representation = value.observation.representation; digest = value.observation.digest; byteCount = value.observation.byteCount
        source = try ResourceSnapshotCoding.encode(value.source); request = try RecordSnapshotCoding.encode(value.request)
        converter = value.result.converterID; converterVersion = value.result.converterVersion; encoding = value.result.encoding
        issues = value.result.issues.map(StoredRichIssue.init)
    }
    func value() throws -> ClipboardRichProposal {
        let request = try RecordSnapshotCoding.request(from: request)
        guard case .create(let record) = request.mutation else { throw TaskPersistenceError.corruptRecord }
        let result = try ClipboardRichResult(converterID: converter, converterVersion: converterVersion, encoding: encoding,
            blocks: Array(record.document.blocks.dropLast()), issues: issues.map { try $0.value() })
        return try .init(observation: .init(id: StoreCoding.uuid(observation), capturedAt: Instant(Date(timeIntervalSinceReferenceDate: capturedAt)),
            representation: representation, byteCount: byteCount, digest: digest), source: ResourceSnapshotCoding.version(from: source),
            result: result, request: request)
    }
}

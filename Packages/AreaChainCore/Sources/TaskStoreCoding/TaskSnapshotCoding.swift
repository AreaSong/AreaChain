import ApplicationCore
import Domain
import Foundation

/// 两个候选仓储共用原私有编码；包内复用不把它升级为同步、备份或公共文件格式。
package enum TaskSnapshotCoding {
    package static func encode(_ definition: TaskDefinition) throws -> Data { try StoreCoding.encode(StoredDefinition(definition)) }
    package static func encode(_ occurrence: TaskOccurrence) throws -> Data { try StoreCoding.encode(StoredOccurrence(occurrence)) }
    package static func definition(from data: Data) throws -> TaskDefinition { try StoreCoding.decode(StoredDefinition.self, from: data).value() }
    package static func occurrence(from data: Data, allowsHistory: Bool = false) throws -> TaskOccurrence {
        let value = try StoreCoding.decode(StoredOccurrence.self, from: data).value()
        guard allowsHistory || !value.facts.contains(where: { $0.restoration != nil }) else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    package static func encode(_ document: ContentDocument) throws -> Data { try StoreCoding.encode(StoredDocument(document)) }

    package static func encodeCanonicalDocument(_ document: ContentDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredDocument(document))
    }
    package static func document(from data: Data) throws -> ContentDocument { try StoreCoding.decode(StoredDocument.self, from: data).value() }
}

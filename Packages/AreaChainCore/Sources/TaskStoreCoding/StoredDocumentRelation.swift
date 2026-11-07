import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum StoredBodyPosition: Codable {
    case object, block(String), tableCell(String, String, String)
    init(_ position: BodyLocation.Position) {
        switch position {
        case .object: self = .object
        case .block(let id): self = .block(id.rawValue.uuidString)
        case .tableCell(let block, let row, let column):
            self = .tableCell(block.rawValue.uuidString, row.rawValue.uuidString, column.rawValue.uuidString)
        }
    }
    func value() throws -> BodyLocation.Position {
        switch self {
        case .object: return .object
        case .block(let id): return try .block(.init(rawValue: StoreCoding.uuid(id)))
        case .tableCell(let block, let row, let column): return try .tableCell(block: .init(rawValue: StoreCoding.uuid(block)),
            row: .init(rawValue: StoreCoding.uuid(row)), column: .init(rawValue: StoreCoding.uuid(column)))
        }
    }
}

enum StoredContentReference: Codable {
    case current(String, String), fixed(String, String, String)
    init(_ reference: ContentReference) {
        let object = reference.object
        switch reference {
        case .current: self = .current(object.library.rawValue.uuidString, object.object.rawValue.uuidString)
        case .fixed(let version): self = .fixed(object.library.rawValue.uuidString, object.object.rawValue.uuidString,
                                               version.contentRevision.rawValue.uuidString)
        }
    }
    func value() throws -> ContentReference {
        switch self {
        case .current(let library, let object): return try .current(StoreCoding.object(library: library, object: object))
        case .fixed(let library, let object, let revision): return try .fixed(.init(object: StoreCoding.object(library: library, object: object),
            contentRevision: .init(rawValue: StoreCoding.uuid(revision))))
        }
    }
}

/// 出现源位置也存原值并验证，不能解码时从当前块位置反推而掩盖损坏。
struct StoredDocumentRelation: Codable {
    let kind: String
    let id: String
    let library: String
    let owner: String
    let position: StoredBodyPosition
    let target: StoredContentReference

    init(kind: DocumentReferenceKind, relation: RelationRef) {
        self.kind = kind == .object ? "object" : "resource"; id = relation.id.rawValue.uuidString
        library = relation.source.owner.library.rawValue.uuidString; owner = relation.source.owner.object.rawValue.uuidString
        position = StoredBodyPosition(relation.source.position); target = StoredContentReference(relation.target)
    }
    func referenceKind() throws -> DocumentReferenceKind {
        switch kind {
        case "object": return .object
        case "resource": return .resource
        default: throw TaskPersistenceError.corruptRecord
        }
    }
    func value() throws -> RelationRef {
        try RelationRef(id: .init(rawValue: StoreCoding.uuid(id)),
            source: .init(owner: StoreCoding.object(library: library, object: owner), position: position.value()), target: target.value())
    }
}

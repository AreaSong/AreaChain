import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct StoredDocument: Codable {
    let format: Int
    let library: String
    let owner: String
    let kind: String
    let revision: String
    let blocks: [StoredBlock]

    init(_ document: ContentDocument) {
        format = 1; library = document.owner.object.library.rawValue.uuidString
        owner = document.owner.object.object.rawValue.uuidString
        kind = document.owner.kind == .record ? "record" : "taskDescription"
        revision = document.revision.rawValue.uuidString; blocks = document.blocks.map(StoredBlock.init)
    }

    func value() throws -> ContentDocument {
        guard format == 1, ["record", "taskDescription"].contains(kind) else { throw TaskPersistenceError.corruptRecord }
        return try ContentDocument(owner: .init(object: StoreCoding.object(library: library, object: owner),
            kind: kind == "record" ? .record : .taskDescription), revision: .init(rawValue: StoreCoding.uuid(revision)),
            blocks: blocks.map { try $0.value() })
    }
}

struct StoredBlock: Codable {
    let id: String
    let content: StoredBlockContent
    init(_ block: ContentBlock) { id = block.id.rawValue.uuidString; content = StoredBlockContent(block.content) }
    func value() throws -> ContentBlock { try ContentBlock(id: .init(rawValue: StoreCoding.uuid(id)), content: content.value()) }
}

enum StoredListMarker: Codable {
    case bullet, numbered(Int), checklist(Bool)
    init(_ marker: DocumentListMarker) {
        switch marker {
        case .bullet: self = .bullet
        case .numbered(let number): self = .numbered(number)
        case .checklist(let checked): self = .checklist(checked)
        }
    }
    var value: DocumentListMarker {
        switch self {
        case .bullet: .bullet
        case .numbered(let number): .numbered(number)
        case .checklist(let checked): .checklist(checked)
        }
    }
}

enum StoredBlockContent: Codable {
    case paragraph(String), heading(Int, String), quote(String), list(StoredListMarker, String), code(String?, String)
    case reference(StoredDocumentRelation), table(StoredDocumentTable)

    init(_ content: ContentBlock.Content) {
        switch content {
        case .paragraph(let text): self = .paragraph(text)
        case .heading(let level, let text): self = .heading(level, text)
        case .quote(let text): self = .quote(text)
        case .listItem(let marker, let text): self = .list(StoredListMarker(marker), text)
        case .code(let language, let text): self = .code(language, text)
        case .reference(let kind, let relation): self = .reference(StoredDocumentRelation(kind: kind, relation: relation))
        case .table(let table): self = .table(StoredDocumentTable(table))
        }
    }

    func value() throws -> ContentBlock.Content {
        switch self {
        case .paragraph(let text): return .paragraph(text)
        case .heading(let level, let text): return .heading(level: level, text: text)
        case .quote(let text): return .quote(text)
        case .list(let marker, let text): return .listItem(marker: marker.value, text: text)
        case .code(let language, let text): return .code(language: language, text: text)
        case .reference(let reference): return try .reference(kind: reference.referenceKind(), relation: reference.value())
        case .table(let table): return try .table(table.value())
        }
    }
}

struct StoredDocumentTable: Codable {
    struct Cell: Codable {
        let column: String
        let text: String
    }
    struct Row: Codable {
        let id: String
        let cells: [Cell]
    }
    let columns: [String]
    let rows: [Row]

    init(_ table: DocumentTable) {
        columns = table.columns.map { $0.rawValue.uuidString }
        rows = table.rows.map { row in .init(id: row.id.rawValue.uuidString,
            cells: row.cells.map { .init(column: $0.column.rawValue.uuidString, text: $0.text) }) }
    }

    func value() throws -> DocumentTable {
        try DocumentTable(columns: columns.map { .init(rawValue: try StoreCoding.uuid($0)) },
            rows: rows.map { row in try .init(id: .init(rawValue: StoreCoding.uuid(row.id)), cells: row.cells.map { cell in
                try .init(column: .init(rawValue: StoreCoding.uuid(cell.column)), text: cell.text)
            }) })
    }
}

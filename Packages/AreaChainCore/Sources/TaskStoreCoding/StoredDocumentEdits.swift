import CoreContracts
import Domain
import Foundation

enum StoredDocumentEdit: Codable {
    case insert(StoredBlock, String?), remove(String), move(String, String?), text(String, String), checklist(String, Bool)
    case reference(String, StoredContentReference), table(String, StoredTableEdit)

    init(_ edit: DocumentEdit) {
        switch edit {
        case .insert(let block, let anchor): self = .insert(StoredBlock(block), anchor?.rawValue.uuidString)
        case .remove(let id): self = .remove(id.rawValue.uuidString)
        case .move(let id, let anchor): self = .move(id.rawValue.uuidString, anchor?.rawValue.uuidString)
        case .replaceText(let id, let text): self = .text(id.rawValue.uuidString, text)
        case .replaceReference(let id, let target): self = .reference(id.rawValue.uuidString, StoredContentReference(target))
        case .setChecklist(let id, let checked): self = .checklist(id.rawValue.uuidString, checked)
        case .table(let id, let edit): self = .table(id.rawValue.uuidString, StoredTableEdit(edit))
        }
    }

    func value() throws -> DocumentEdit {
        func block(_ text: String) throws -> BodyBlockID { .init(rawValue: try StoreCoding.uuid(text)) }
        switch self {
        case .insert(let item, let anchor): return try .insert(item.value(), before: anchor.map(block))
        case .remove(let id): return try .remove(block(id))
        case .move(let id, let anchor): return try .move(block(id), before: anchor.map(block))
        case .text(let id, let text): return try .replaceText(block(id), text)
        case .reference(let id, let target): return try .replaceReference(block(id), target: target.value())
        case .checklist(let id, let checked): return try .setChecklist(block(id), checked: checked)
        case .table(let id, let edit): return try .table(block(id), edit.value())
        }
    }
}

enum StoredTableEdit: Codable {
    struct Cell: Codable { let column: String; let text: String }
    struct RowValue: Codable { let row: String; let text: String }
    case cell(String, String, String), insertRow(String, [Cell], String?), removeRow(String), moveRow(String, String?)
    case insertColumn(String, [RowValue], String?), removeColumn(String), moveColumn(String, String?)

    init(_ edit: DocumentTableEdit) {
        switch edit {
        case .setCell(let row, let column, let text): self = .cell(row.rawValue.uuidString, column.rawValue.uuidString, text)
        case .insertRow(let row, let anchor):
            self = .insertRow(row.id.rawValue.uuidString, row.cells.map { .init(column: $0.column.rawValue.uuidString, text: $0.text) },
                              anchor?.rawValue.uuidString)
        case .removeRow(let id): self = .removeRow(id.rawValue.uuidString)
        case .moveRow(let id, let anchor): self = .moveRow(id.rawValue.uuidString, anchor?.rawValue.uuidString)
        case .insertColumn(let id, let values, let anchor):
            self = .insertColumn(id.rawValue.uuidString, values.map { .init(row: $0.key.rawValue.uuidString, text: $0.value) }
                .sorted { $0.row < $1.row }, anchor?.rawValue.uuidString)
        case .removeColumn(let id): self = .removeColumn(id.rawValue.uuidString)
        case .moveColumn(let id, let anchor): self = .moveColumn(id.rawValue.uuidString, anchor?.rawValue.uuidString)
        }
    }

    func value() throws -> DocumentTableEdit {
        func row(_ text: String) throws -> TableRowID { .init(rawValue: try StoreCoding.uuid(text)) }
        func column(_ text: String) throws -> TableColumnID { .init(rawValue: try StoreCoding.uuid(text)) }
        switch self {
        case .cell(let r, let c, let text): return try .setCell(row: row(r), column: column(c), text: text)
        case .insertRow(let id, let cells, let anchor):
            return try .insertRow(.init(id: row(id), cells: cells.map { try .init(column: column($0.column), text: $0.text) }),
                                  before: anchor.map(row))
        case .removeRow(let id): return try .removeRow(row(id))
        case .moveRow(let id, let anchor): return try .moveRow(row(id), before: anchor.map(row))
        case .insertColumn(let id, let values, let anchor):
            var mapped: [TableRowID: String] = [:]
            for value in values {
                let key = try row(value.row)
                guard mapped.updateValue(value.text, forKey: key) == nil else { throw DocumentValidation.invalidTable }
            }
            return try .insertColumn(column(id), values: mapped, before: anchor.map(column))
        case .removeColumn(let id): return try .removeColumn(column(id))
        case .moveColumn(let id, let anchor): return try .moveColumn(column(id), before: anchor.map(column))
        }
    }
}

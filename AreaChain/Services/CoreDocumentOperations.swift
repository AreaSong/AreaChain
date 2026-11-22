import CoreContracts
import Domain

/// 界面与完整命令共用的类型化正文意图；提交边界由显式目标（草稿或持久对象）决定。
enum CoreDocumentTextKind: String, CaseIterable {
    case paragraph, heading, quote, bullet, numbered, checklist, code
}

enum CoreDocumentOperation {
    case insertText(CoreDocumentTextKind, text: String, before: BodyBlockID?)
    case setText(BodyBlockID, String)
    case removeBlock(BodyBlockID)
    case moveBlock(BodyBlockID, before: BodyBlockID?)
    case checklist(BodyBlockID, Bool)
    case insertTable(before: BodyBlockID?)
    case importCSV(DocumentTable, before: BodyBlockID?)
    case setCell(BodyBlockID, row: TableRowID, column: TableColumnID, text: String)
    case insertRow(BodyBlockID, before: TableRowID?)
    case removeRow(BodyBlockID, TableRowID)
    case moveRow(BodyBlockID, TableRowID, before: TableRowID?)
    case insertColumn(BodyBlockID, before: TableColumnID?)
    case removeColumn(BodyBlockID, TableColumnID)
    case moveColumn(BodyBlockID, TableColumnID, before: TableColumnID?)
    case insertReference(ContentReference, before: BodyBlockID?)
    case replaceReference(BodyBlockID, ContentReference)
    case undoDraft, redoDraft
}

@MainActor enum CoreDocumentOperations {
    static func apply(_ operation: CoreDocumentOperation, to editor: CoreDocumentEditorSession) throws {
        switch operation {
        case .undoDraft: try editor.undoDraft()
        case .redoDraft: try editor.redoDraft()
        default: try editor.stage(edits(operation, in: editor.document))
        }
    }

    /// 新身份只在准备此操作时生成一次；请求重试使用保存的DocumentEdits，不重新调用准备。
    static func edits(_ operation: CoreDocumentOperation, in document: ContentDocument) throws -> [DocumentEdit] {
        switch operation {
        case .insertText(let kind, let text, let before):
            return [.insert(try ContentBlock(id: .fresh(), content: content(kind, text: text)), before: before)]
        case .setText(let id, let text): return [.replaceText(id, text)]
        case .removeBlock(let id): return [.remove(id)]
        case .moveBlock(let id, let before): return [.move(id, before: before)]
        case .checklist(let id, let checked): return [.setChecklist(id, checked: checked)]
        case .insertTable(let before): return [.insert(try newTable(), before: before)]
        case .importCSV(let table, let before): return [.insert(try .init(id: .fresh(), content: .table(table)), before: before)]
        case .setCell(let block, let row, let column, let text): return [.table(block, .setCell(row: row, column: column, text: text))]
        case .insertRow(let block, let before):
            let table = try table(block, in: document)
            let row = DocumentTableRow(id: .fresh(), cells: table.columns.map { .init(column: $0, text: "") })
            return [.table(block, .insertRow(row, before: before))]
        case .removeRow(let block, let row): return [.table(block, .removeRow(row))]
        case .moveRow(let block, let row, let before): return [.table(block, .moveRow(row, before: before))]
        case .insertColumn(let block, let before):
            let table = try table(block, in: document)
            let values = Dictionary(uniqueKeysWithValues: table.rows.map { ($0.id, "") })
            return [.table(block, .insertColumn(.fresh(), values: values, before: before))]
        case .removeColumn(let block, let column): return [.table(block, .removeColumn(column))]
        case .moveColumn(let block, let column, let before): return [.table(block, .moveColumn(column, before: before))]
        case .insertReference(let target, let before):
            let id = BodyBlockID.fresh()
            let relation = try RelationRef(id: .fresh(), source: .init(owner: document.owner.object, position: .block(id)), target: target)
            return [.insert(try ContentBlock(id: id, content: .reference(kind: .object, relation: relation)), before: before)]
        case .replaceReference(let id, let target): return [.replaceReference(id, target: target)]
        case .undoDraft, .redoDraft: throw CoreDocumentEditorError.noHistory
        }
    }

    private static func content(_ kind: CoreDocumentTextKind, text: String) -> ContentBlock.Content {
        switch kind {
        case .paragraph: .paragraph(text)
        case .heading: .heading(level: 2, text: text)
        case .quote: .quote(text)
        case .bullet: .listItem(marker: .bullet, text: text)
        case .numbered: .listItem(marker: .numbered(1), text: text)
        case .checklist: .listItem(marker: .checklist(false), text: text)
        case .code: .code(language: nil, text: text)
        }
    }

    private static func newTable() throws -> ContentBlock {
        let columns = [TableColumnID.fresh(), .fresh()]
        let rows = (0..<2).map { _ in DocumentTableRow(id: .fresh(), cells: columns.map { .init(column: $0, text: "") }) }
        return try ContentBlock(id: .fresh(), content: .table(DocumentTable(columns: columns, rows: rows)))
    }

    nonisolated static func table(rows: [[String]]) throws -> DocumentTable {
        let columns = (rows.first ?? []).map { _ in TableColumnID.fresh() }
        guard rows.allSatisfy({ $0.count == columns.count }) else { throw DocumentValidation.invalidTable }
        let rows = rows.map { row in
            DocumentTableRow(id: .fresh(), cells: zip(columns, row).map { .init(column: $0, text: $1) })
        }
        return try .init(columns: columns, rows: rows)
    }

    static func tableBlocks(in document: ContentDocument) -> [ContentBlock] {
        document.blocks.filter {
            if case .table = $0.content { return true }
            return false
        }
    }

    static func table(_ id: BodyBlockID, in document: ContentDocument) throws -> DocumentTable {
        guard let block = document.blocks.first(where: { $0.id == id }), case .table(let table) = block.content else {
            throw DocumentValidation.missingBlock
        }
        return table
    }
}

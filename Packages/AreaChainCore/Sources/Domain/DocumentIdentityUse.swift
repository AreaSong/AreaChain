import CoreContracts

/// 仅拦截同批已观察身份的重用；跨修订墓碑与全局创建资格不由纯正文快照证明。
struct DocumentIdentityUse {
    var blocks: Set<BodyBlockID>
    var rows: [BodyBlockID: Set<TableRowID>]
    var columns: [BodyBlockID: Set<TableColumnID>]
    var relations: Set<RelationID>

    init(document: ContentDocument) {
        blocks = Set(document.blocks.map(\.id)); rows = [:]; columns = [:]
        relations = Set(document.relations.map(\.id))
        for block in document.blocks { recordTable(block) }
    }

    mutating func reserve(_ edit: DocumentEdit) throws {
        switch edit {
        case .insert(let block, _):
            guard blocks.insert(block.id).inserted else { throw DocumentValidation.duplicateBlockID }
            if case .reference(_, let relation) = block.content {
                guard relations.insert(relation.id).inserted else { throw DocumentValidation.duplicateRelationID }
            }
            recordTable(block)
        case .table(let block, .insertRow(let row, _)):
            guard rows[block, default: []].insert(row.id).inserted else { throw DocumentValidation.duplicateTableRowID }
        case .table(let block, .insertColumn(let column, _, _)):
            guard columns[block, default: []].insert(column).inserted else { throw DocumentValidation.duplicateTableColumnID }
        default: break
        }
    }

    private mutating func recordTable(_ block: ContentBlock) {
        guard case .table(let table) = block.content else { return }
        rows[block.id] = Set(table.rows.map(\.id)); columns[block.id] = Set(table.columns)
    }
}

import CoreContracts

public struct DocumentTableCopyIDs: Equatable, Sendable {
    public let rows: [TableRowID: TableRowID]
    public let columns: [TableColumnID: TableColumnID]
    public init(rows: [TableRowID: TableRowID], columns: [TableColumnID: TableColumnID]) { self.rows = rows; self.columns = columns }
}

public struct DocumentCopyIDs: Equatable, Sendable {
    public let blocks: [BodyBlockID: BodyBlockID]
    public let tables: [BodyBlockID: DocumentTableCopyIDs]
    public let relations: [RelationID: RelationID]
    public init(blocks: [BodyBlockID: BodyBlockID], tables: [BodyBlockID: DocumentTableCopyIDs], relations: [RelationID: RelationID]) {
        self.blocks = blocks; self.tables = tables; self.relations = relations
    }
}

public struct DocumentCopyResult: Equatable, Sendable {
    public let document: ContentDocument
    public let locations: [BodyLocation: BodyLocation]
    public let identities: DocumentCopyIDs
}

extension ContentDocument {
    /// 只证明相对源快照的不同身份与完整映射；新 owner/ID 在持久层尚不存在仍需创建前置检查。
    public func copying(to newOwner: DocumentOwner, revision newRevision: ContentRevision,
                        identities: DocumentCopyIDs) throws -> DocumentCopyResult {
        try LibraryScope(library: owner.object.library).validate(newOwner.object)
        guard newOwner.object != owner.object else { throw DocumentValidation.copyNeedsNewOwner }
        guard newRevision != revision else { throw DomainValidation.unchangedRevision }
        try validateCopy(identities)
        var locations: [BodyLocation: BodyLocation] = [.init(owner: owner.object, position: .object):
            .init(owner: newOwner.object, position: .object)]
        let copied = try blocks.map { block in
            guard let id = identities.blocks[block.id] else { throw DocumentValidation.invalidCopyMap }
            locations[.init(owner: owner.object, position: .block(block.id))] = .init(owner: newOwner.object, position: .block(id))
            let content = try copiedContent(block, id: id, newOwner: newOwner, identities: identities, locations: &locations)
            return try ContentBlock(id: id, content: content)
        }
        let document = try ContentDocument(owner: newOwner, revision: newRevision, blocks: copied)
        return DocumentCopyResult(document: document, locations: locations, identities: identities)
    }

    private func validateCopy(_ ids: DocumentCopyIDs) throws {
        try distinctCopy(ids.blocks, source: Set(blocks.map(\.id)))
        try distinctCopy(ids.relations, source: Set(relations.map(\.id)))
        let tableBlocks = blocks.filter { if case .table = $0.content { return true }; return false }
        guard Set(ids.tables.keys) == Set(tableBlocks.map(\.id)) else { throw DocumentValidation.invalidCopyMap }
        for block in tableBlocks {
            guard case .table(let table) = block.content, let mapped = ids.tables[block.id] else { throw DocumentValidation.invalidCopyMap }
            try distinctCopy(mapped.rows, source: Set(table.rows.map(\.id)))
            try distinctCopy(mapped.columns, source: Set(table.columns))
        }
    }

    private func distinctCopy<ID: Hashable>(_ mapping: [ID: ID], source: Set<ID>) throws {
        let values = Set(mapping.values)
        guard Set(mapping.keys) == source, values.count == mapping.count, values.isDisjoint(with: source) else {
            throw DocumentValidation.invalidCopyMap
        }
    }

    private func copiedContent(_ block: ContentBlock, id: BodyBlockID, newOwner: DocumentOwner,
                               identities: DocumentCopyIDs, locations: inout [BodyLocation: BodyLocation]) throws -> ContentBlock.Content {
        switch block.content {
        case .reference(let kind, let relation):
            guard let relationID = identities.relations[relation.id] else { throw DocumentValidation.invalidCopyMap }
            let copied = try RelationRef(id: relationID, source: .init(owner: newOwner.object, position: .block(id)), target: relation.target)
            return .reference(kind: kind, relation: copied)
        case .table(let table):
            guard let mapped = identities.tables[block.id] else { throw DocumentValidation.invalidCopyMap }
            return .table(try copiedTable(table, blocks: (source: block.id, copy: id), newOwner: newOwner,
                                          ids: mapped, locations: &locations))
        default: return block.content
        }
    }

    private func copiedTable(_ table: DocumentTable, blocks: (source: BodyBlockID, copy: BodyBlockID),
                             newOwner: DocumentOwner, ids: DocumentTableCopyIDs,
                             locations: inout [BodyLocation: BodyLocation]) throws -> DocumentTable {
        let columns = try table.columns.map { column in
            guard let id = ids.columns[column] else { throw DocumentValidation.invalidCopyMap }
            return id
        }
        let rows = try table.rows.map { row in
            guard let rowID = ids.rows[row.id] else { throw DocumentValidation.invalidCopyMap }
            let cells = try row.cells.map { cell in
                guard let column = ids.columns[cell.column] else { throw DocumentValidation.invalidCopyMap }
                locations[.init(owner: owner.object, position: .tableCell(block: blocks.source, row: row.id, column: cell.column))] =
                    .init(owner: newOwner.object, position: .tableCell(block: blocks.copy, row: rowID, column: column))
                return DocumentTableCell(column: column, text: cell.text)
            }
            return DocumentTableRow(id: rowID, cells: cells)
        }
        return try DocumentTable(columns: columns, rows: rows)
    }
}

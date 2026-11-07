import CoreContracts

public enum DocumentTableEdit: Equatable, Sendable {
    case setCell(row: TableRowID, column: TableColumnID, text: String)
    case insertRow(DocumentTableRow, before: TableRowID?)
    case removeRow(TableRowID)
    case moveRow(TableRowID, before: TableRowID?)
    case insertColumn(TableColumnID, values: [TableRowID: String], before: TableColumnID?)
    case removeColumn(TableColumnID)
    case moveColumn(TableColumnID, before: TableColumnID?)

    public static func == (lhs: DocumentTableEdit, rhs: DocumentTableEdit) -> Bool {
        switch (lhs, rhs) {
        case (.setCell(let row, let column, let text), .setCell(let otherRow, let otherColumn, let otherText)):
            return row == otherRow && column == otherColumn && DocumentText.equal(text, otherText)
        case (.insertRow(let left, let anchor), .insertRow(let right, let other)): return left == right && anchor == other
        case (.removeRow(let left), .removeRow(let right)): return left == right
        case (.moveRow(let left, let anchor), .moveRow(let right, let other)): return left == right && anchor == other
        case (.insertColumn(let column, let values, let anchor), .insertColumn(let otherColumn, let otherValues, let otherAnchor)):
            return column == otherColumn && anchor == otherAnchor && DocumentText.equal(values, otherValues)
        case (.removeColumn(let left), .removeColumn(let right)): return left == right
        case (.moveColumn(let left, let anchor), .moveColumn(let right, let other)): return left == right && anchor == other
        default: return false
        }
    }
}

extension DocumentTable {
    func applying(_ edit: DocumentTableEdit) throws -> DocumentTable {
        var columns = columns
        var rows = rows
        switch edit {
        case .setCell(let row, let column, let text):
            _ = try self.text(row: row, column: column)
            rows = rows.map { item in
                guard item.id == row else { return item }
                return .init(id: item.id, cells: item.cells.map { $0.column == column ? .init(column: column, text: text) : $0 })
            }
        case .insertRow(let row, let anchor):
            let index = try rowIndex(anchor, in: rows)
            rows.insert(row, at: index)
        case .removeRow(let id):
            let index = try rowIndex(id, in: rows)
            rows.remove(at: index)
        case .moveRow(let id, let anchor):
            let source = try rowIndex(id, in: rows)
            if id == anchor { return self }
            let row = rows.remove(at: source)
            rows.insert(row, at: try rowIndex(anchor, in: rows))
        case .insertColumn(let id, let values, let anchor):
            guard Set(values.keys) == Set(rows.map(\.id)) else { throw DocumentValidation.invalidTable }
            let index = try columnIndex(anchor, in: columns)
            columns.insert(id, at: index)
            rows = try rows.map { row in
                guard let text = values[row.id] else { throw DocumentValidation.invalidTable }
                var cells = row.cells; cells.insert(.init(column: id, text: text), at: index)
                return .init(id: row.id, cells: cells)
            }
        case .removeColumn(let id):
            let index = try columnIndex(id, in: columns)
            columns.remove(at: index)
            rows = rows.map { row in .init(id: row.id, cells: row.cells.filter { $0.column != id }) }
        case .moveColumn(let id, let anchor):
            let source = try columnIndex(id, in: columns)
            if id == anchor { return self }
            columns.remove(at: source)
            columns.insert(id, at: try columnIndex(anchor, in: columns))
            rows = try reordered(rows, columns: columns)
        }
        return try DocumentTable(columns: columns, rows: rows)
    }

    private func rowIndex(_ id: TableRowID?, in rows: [DocumentTableRow]) throws -> Int {
        guard let id else { return rows.count }
        guard let index = rows.firstIndex(where: { $0.id == id }) else { throw DocumentValidation.missingRow }
        return index
    }

    private func columnIndex(_ id: TableColumnID?, in columns: [TableColumnID]) throws -> Int {
        guard let id else { return columns.count }
        guard let index = columns.firstIndex(of: id) else { throw DocumentValidation.missingColumn }
        return index
    }

    private func reordered(_ rows: [DocumentTableRow], columns: [TableColumnID]) throws -> [DocumentTableRow] {
        try rows.map { row in
            let cells = try columns.map { column in
                guard let cell = row.cells.first(where: { $0.column == column }) else { throw DocumentValidation.missingColumn }
                return cell
            }
            return DocumentTableRow(id: row.id, cells: cells)
        }
    }
}

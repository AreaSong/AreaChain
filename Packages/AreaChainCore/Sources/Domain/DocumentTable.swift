import CoreContracts

public struct DocumentTableCell: Equatable, Sendable {
    public let column: TableColumnID
    public let text: String
    public init(column: TableColumnID, text: String) { self.column = column; self.text = text }
    public static func == (lhs: DocumentTableCell, rhs: DocumentTableCell) -> Bool {
        lhs.column == rhs.column && DocumentText.equal(lhs.text, rhs.text)
    }
}

public struct DocumentTableRow: Equatable, Sendable {
    public let id: TableRowID
    public let cells: [DocumentTableCell]
    public init(id: TableRowID, cells: [DocumentTableCell]) { self.id = id; self.cells = cells }
}

/// 平面矩形文字表格；行列身份在本表格块内唯一，定位同时绑定块，不以数组偏移持久绑定。
public struct DocumentTable: Equatable, Sendable {
    public let columns: [TableColumnID]
    public let rows: [DocumentTableRow]

    public init(columns: [TableColumnID], rows: [DocumentTableRow]) throws {
        guard !columns.isEmpty, !rows.isEmpty else { throw DocumentValidation.emptyTable }
        guard Set(columns).count == columns.count else { throw DocumentValidation.duplicateTableColumnID }
        guard Set(rows.map(\.id)).count == rows.count else { throw DocumentValidation.duplicateTableRowID }
        guard rows.allSatisfy({ $0.cells.map(\.column) == columns }) else { throw DocumentValidation.invalidTable }
        self.columns = columns; self.rows = rows
    }

    public func text(row: TableRowID, column: TableColumnID) throws -> String {
        guard let row = rows.first(where: { $0.id == row }) else { throw DocumentValidation.missingRow }
        guard let cell = row.cells.first(where: { $0.column == column }) else { throw DocumentValidation.missingColumn }
        return cell.text
    }
}

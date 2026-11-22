import CoreContracts
import Domain
import SwiftUI

struct CoreDocumentTableEditor: View {
    @Bindable var editor: CoreDocumentEditorSession
    let block: BodyBlockID
    let table: DocumentTable
    let actions: CoreDocumentEditorActions
    var readOnly = false
    var allowsLocationOpen = true
    @Environment(\.locale) private var locale
    @State private var rowPage = 0
    @State private var columnPage = 0
    @State private var markedCell: BodyLocation.Position?
    @State private var revealCell: BodyLocation.Position?
    private static let rowLimit = 8
    private static let columnLimit = 6

    private var usesPages: Bool { table.rows.count > (Self.rowLimit * Self.columnLimit) / table.columns.count }
    private var rows: Range<Int> { visibleRange(table.rows.count, page: rowPage, limit: Self.rowLimit) }
    private var columns: Range<Int> { visibleRange(table.columns.count, page: columnPage, limit: Self.columnLimit) }

    var body: some View {
        let shownRows = Array(table.rows.enumerated())[rows]
        let shownColumns = Array(table.columns.enumerated())[columns]
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if !readOnly { HStack {
                Button("content.table.row.add") { actions.apply(.insertRow(block, before: nil)) }
                    .accessibilityIdentifier("content.table.row.add")
                Button("content.table.column.add") { actions.apply(.insertColumn(block, before: nil)) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(markedCell != nil) }
            if usesPages {
                pager(.rows)
                pager(.columns)
            }
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: DaybookSpacing.sm, verticalSpacing: DaybookSpacing.sm) {
                    GridRow {
                        Color.clear.frame(width: DaybookMetrics.inputHeight * 2, height: DaybookMetrics.controlHeight)
                        ForEach(shownColumns, id: \.element) { index, column in columnHeader(column, index: index) }
                    }
                    ForEach(shownRows, id: \.element.id) { index, row in
                        GridRow {
                            rowHeader(row.id, index: index)
                            ForEach(Array(row.cells[columns]), id: \.column) { cell in cellInput(cell, row: row.id) }
                        }
                    }
                }
            }
        }
        .onChange(of: table.rows.count) { _, _ in rowPage = clampedPage(rowPage, count: table.rows.count, limit: Self.rowLimit) }
        .onChange(of: table.columns.count) { _, _ in columnPage = clampedPage(columnPage, count: table.columns.count, limit: Self.columnLimit) }
        .onChange(of: editor.id, initial: true) { _, _ in
            rowPage = 0; columnPage = 0; markedCell = nil
            revealLocationPage()
        }
        .onChange(of: editor.location) { _, _ in revealLocationPage() }
    }

    private enum Axis: String { case rows, columns }

    private func pager(_ axis: Axis) -> some View {
        let range = axis == .rows ? rows : columns
        let count = axis == .rows ? table.rows.count : table.columns.count
        let key = "content.table.page." + axis.rawValue
        return HStack(spacing: DaybookSpacing.sm) {
            DaybookIconButton(systemName: "chevron.left", label: LocalizedStringKey(key + ".previous"), size: .inline) {
                changePage(axis, by: -1)
            }.accessibilityIdentifier(key + ".previous").disabled(range.lowerBound == 0 || markedCell != nil)
            Text(L10n.format(key, locale: locale, range.lowerBound + 1, range.upperBound, count)).font(DaybookType.caption)
                .accessibilityIdentifier(key + ".range")
            DaybookIconButton(systemName: "chevron.right", label: LocalizedStringKey(key + ".next"), size: .inline) {
                changePage(axis, by: 1)
            }.accessibilityIdentifier(key + ".next").disabled(range.upperBound == count || markedCell != nil)
        }
    }

    private func changePage(_ axis: Axis, by offset: Int) {
        guard markedCell == nil else { return }
        revealCell = nil
        switch axis {
        case .rows: rowPage = clampedPage(rowPage + offset, count: table.rows.count, limit: Self.rowLimit)
        case .columns: columnPage = clampedPage(columnPage + offset, count: table.columns.count, limit: Self.columnLimit)
        }
    }

    private func clampedPage(_ page: Int, count: Int, limit: Int) -> Int { min(max(page, 0), (count - 1) / limit) }

    private func visibleRange(_ count: Int, page: Int, limit: Int) -> Range<Int> {
        guard usesPages else { return 0..<count }
        let start = clampedPage(page, count: count, limit: limit) * limit
        return start..<min(start + limit, count)
    }

    private func revealLocationPage() {
        revealCell = nil
        guard readOnly, case .tableCell(let location, let row, let column) = editor.location, location == block,
              let rowIndex = table.rows.firstIndex(where: { $0.id == row }), let columnIndex = table.columns.firstIndex(of: column) else { return }
        revealCell = editor.location
        if usesPages {
            rowPage = rowIndex / Self.rowLimit
            columnPage = columnIndex / Self.columnLimit
        }
    }

    private func cellInput(_ cell: DocumentTableCell, row: TableRowID) -> some View {
        let position = BodyLocation.Position.tableCell(block: block, row: row, column: cell.column)
        return VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            if readOnly {
                Text(cell.text).textSelection(.enabled).frame(width: DaybookMetrics.inputHeight * 4)
            } else { CoreDocumentTextInput(text: Binding(get: { (try? editor.text(at: position)) ?? cell.text },
                set: { actions.apply(.setCell(block, row: row, column: cell.column, text: $0)) }),
                placeholder: L10n.string("content.table.cell", locale: locale), submit: actions.save,
                onMarkedTextChange: { marked in
                    if marked { markedCell = position }
                    else if markedCell == position { markedCell = nil }
                })
                .frame(width: DaybookMetrics.inputHeight * 4, height: DaybookMetrics.inputHeight * 2) }
            Button("content.location.open") { actions.locate(position) }.disabled(!allowsLocationOpen)
                .accessibilityIdentifier("content.table.location." + row.rawValue.uuidString + "." + cell.column.rawValue.uuidString)
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
        .id(position)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(CoreDocumentLocationReveal.cellIdentifier(editor.id, block: block, row: row, column: cell.column))
        .background {
            if revealCell == position { CoreDocumentLocationReveal(requestID: editor.id) }
        }
    }

    private func rowHeader(_ row: TableRowID, index: Int) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text(L10n.format("content.table.row.number", locale: locale, index + 1)).font(DaybookType.caption)
            if !readOnly { HStack(spacing: DaybookSpacing.xs) {
                DaybookIconButton(systemName: "arrow.up", label: "content.move.up", size: .inline) {
                    moveRow(row, offset: -1)
                }.disabled(index == 0)
                DaybookIconButton(systemName: "arrow.down", label: "content.move.down", size: .inline) {
                    moveRow(row, offset: 1)
                }.disabled(index + 1 == table.rows.count)
                DaybookIconButton(systemName: "minus.circle", label: "content.table.row.remove", size: .inline) {
                    actions.apply(.removeRow(block, row))
                }.disabled(table.rows.count == 1)
            }.disabled(markedCell != nil) }
        }
    }

    private var currentTable: DocumentTable? {
        guard let value = editor.document.blocks.first(where: { $0.id == block }), case .table(let table) = value.content else { return nil }
        return table
    }
    private func moveRow(_ row: TableRowID, offset: Int) {
        guard let table = currentTable, let index = table.rows.firstIndex(where: { $0.id == row }) else { return }
        if offset < 0, index > 0 { actions.apply(.moveRow(block, row, before: table.rows[index - 1].id)) }
        if offset > 0, index + 1 < table.rows.count {
            actions.apply(.moveRow(block, row, before: index + 2 < table.rows.count ? table.rows[index + 2].id : nil))
        }
    }
    private func moveColumn(_ column: TableColumnID, offset: Int) {
        guard let table = currentTable, let index = table.columns.firstIndex(of: column) else { return }
        if offset < 0, index > 0 { actions.apply(.moveColumn(block, column, before: table.columns[index - 1])) }
        if offset > 0, index + 1 < table.columns.count {
            actions.apply(.moveColumn(block, column, before: index + 2 < table.columns.count ? table.columns[index + 2] : nil))
        }
    }

    private func columnHeader(_ column: TableColumnID, index: Int) -> some View {
        HStack(spacing: DaybookSpacing.xs) {
            Text(L10n.format("content.table.column.number", locale: locale, index + 1)).font(DaybookType.caption)
            if !readOnly { DaybookIconButton(systemName: "arrow.left", label: "content.move.left", size: .inline) {
                moveColumn(column, offset: -1)
            }.disabled(index == 0)
            DaybookIconButton(systemName: "arrow.right", label: "content.move.right", size: .inline) {
                moveColumn(column, offset: 1)
            }.disabled(index + 1 == table.columns.count)
            DaybookIconButton(systemName: "minus.circle", label: "content.table.column.remove", size: .inline) {
                actions.apply(.removeColumn(block, column))
            }.disabled(table.columns.count == 1) }
        }
        .disabled(markedCell != nil)
    }
}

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

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if !readOnly { HStack {
                Button("content.table.row.add") { actions.apply(.insertRow(block, before: nil)) }
                Button("content.table.column.add") { actions.apply(.insertColumn(block, before: nil)) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)) }
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: DaybookSpacing.sm, verticalSpacing: DaybookSpacing.sm) {
                    GridRow {
                        Color.clear.frame(width: DaybookMetrics.inputHeight * 2, height: DaybookMetrics.controlHeight)
                        ForEach(Array(table.columns.enumerated()), id: \.element) { index, column in columnHeader(column, index: index) }
                    }
                    ForEach(Array(table.rows.enumerated()), id: \.element.id) { index, row in
                        GridRow {
                            rowHeader(row.id, index: index)
                            ForEach(row.cells, id: \.column) { cell in cellInput(cell, row: row.id) }
                        }
                    }
                }
            }
        }
    }

    private func cellInput(_ cell: DocumentTableCell, row: TableRowID) -> some View {
        let position = BodyLocation.Position.tableCell(block: block, row: row, column: cell.column)
        return VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            if readOnly {
                Text(cell.text).textSelection(.enabled).frame(width: DaybookMetrics.inputHeight * 4)
            } else { CoreDocumentTextInput(text: Binding(get: { (try? editor.text(at: position)) ?? cell.text },
                set: { actions.apply(.setCell(block, row: row, column: cell.column, text: $0)) }),
                placeholder: L10n.string("content.table.cell", locale: locale), submit: actions.save)
                .frame(width: DaybookMetrics.inputHeight * 4, height: DaybookMetrics.inputHeight * 2) }
            Button("content.location.open") { actions.locate(position) }.disabled(!allowsLocationOpen)
                .accessibilityIdentifier("content.table.location." + row.rawValue.uuidString + "." + cell.column.rawValue.uuidString)
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
        .id(position)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(CoreDocumentLocationReveal.cellIdentifier(editor.id, block: block, row: row, column: cell.column))
        .background {
            if readOnly, editor.location == position { CoreDocumentLocationReveal(requestID: editor.id) }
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
            } }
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
    }
}

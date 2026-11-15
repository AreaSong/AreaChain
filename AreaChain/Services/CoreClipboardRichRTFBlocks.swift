import AppKit
import CoreContracts
import Domain
import Foundation

final class CoreClipboardRichRTFBlocks {
    let decoded: NSAttributedString
    let structure: CoreClipboardRichRTFStructure
    let state: CoreClipboardRichState
    private var table: NSTextTable?
    private var cells: [[Int: String]] = []
    private var previousCell: (Int, Int)?
    private var listCounts: [Int: Int] = [:]
    private var nativeLists: [Int: NSTextList] = [:]
    init(decoded: NSAttributedString, structure: CoreClipboardRichRTFStructure, state: CoreClipboardRichState) {
        self.decoded = decoded; self.structure = structure; self.state = state
    }
    func append() throws {
        let text = decoded.string as NSString
        var location = 0, index = 0
        while location < text.length, !state.blocked {
            guard state.visit(depth: 0), index < structure.paragraphs.count else { block("rtf.paragraph-count"); break }
            let range = text.paragraphRange(for: .init(location: location, length: 0))
            let style = decoded.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle ?? NSParagraphStyle.default
            audit(range, style: style)
            let expected = structure.paragraphs[index], value = text.substring(with: range)
            if let cell = expected.cell { appendCell(value, style: style, row: cell.row, column: cell.column) }
            else {
                try flushTable()
                guard style.textBlocks.isEmpty else { block("rtf.unexpected-table"); break }
                if let list = expected.list { try appendList(value, style: style, index: list) }
                else if !style.textLists.isEmpty { block("rtf.unexpected-list") }
                else if (1...6).contains(style.headerLevel) { try state.append(.heading(level: style.headerLevel, text: value)) }
                else { try state.append(.paragraph(value)) }
            }
            location = NSMaxRange(range); index += 1
        }
        if index != structure.paragraphs.count { block("rtf.paragraph-count") }
        try flushTable()
    }
    private func block(_ detail: String) { state.issue(.nestedStructure, detail, blocking: true) }
    private func audit(_ range: NSRange, style: NSParagraphStyle) {
        decoded.enumerateAttributes(in: range) { attributes, _, _ in
            if attributes[.attachment] != nil { state.issue(.unknownFeature, "rtf.attachment") }
            let other = attributes[.paragraphStyle] as? NSParagraphStyle ?? NSParagraphStyle.default
            if other.textLists.count != style.textLists.count || other.textBlocks.count != style.textBlocks.count ||
                !zip(other.textLists, style.textLists).allSatisfy({ $0 === $1 }) ||
                !zip(other.textBlocks, style.textBlocks).allSatisfy({ $0 === $1 }) { block("rtf.mixed-paragraph-structure") }
        }
    }
    private func appendList(_ value: String, style: NSParagraphStyle, index: Int) throws {
        guard style.textLists.count == 1, let native = style.textLists.first, let original = structure.lists[index],
              native.startingItemNumber == original.start, native.listOptions.isEmpty else { block("rtf.list-metadata"); return }
        let format = native.markerFormat.rawValue
        guard original.decimal ? ["{decimal}", "{decimal}."].contains(format) : ["{disc}", "•"].contains(format) else {
            block("rtf.list-marker"); return
        }
        if let prior = nativeLists[index], prior !== native { block("rtf.list-identity"); return }
        nativeLists[index] = native
        let number = original.start + (listCounts[index] ?? 0)
        listCounts[index, default: 0] += 1
        try state.append(.listItem(marker: original.decimal ? .numbered(number) : .bullet, text: value))
    }
    private func appendCell(_ value: String, style: NSParagraphStyle, row: Int, column: Int) {
        guard style.textLists.isEmpty, style.textBlocks.count == 1, let block = style.textBlocks.first as? NSTextTableBlock,
              block.rowSpan == 1, block.columnSpan == 1, block.startingRow == row, block.startingColumn == column,
              row < structure.rows.count, block.table.numberOfColumns == structure.rows[row].count else {
            self.block("rtf.table-metadata"); return
        }
        if let table, table !== block.table { self.block("rtf.multiple-table-identity"); return }
        table = block.table
        if cells.count <= row { cells.append([:]) }
        if previousCell?.0 != row || previousCell?.1 != column {
            if cells[row][column] != nil { self.block("rtf.repeated-cell"); return }
            previousCell = (row, column)
        }
        cells[row][column, default: ""] += value
    }
    private func flushTable() throws {
        guard table != nil else { return }
        defer { table = nil; cells = []; previousCell = nil }
        guard cells.count == structure.rows.count, let count = structure.rows.first?.count,
              cells.allSatisfy({ $0.count == count }) else { block("rtf.table-cell-count"); return }
        let columns = (0..<count).map { _ in TableColumnID.fresh() }
        state.issue(.layout, CoreClipboardRichRTFLoss.columnWidths)
        let rows = cells.map { entries in
            DocumentTableRow(id: .fresh(), cells: columns.enumerated().map { column, id in
                var text = entries[column] ?? ""
                if text.hasSuffix("\n") { text.removeLast() }
                return .init(column: id, text: text)
            })
        }
        try state.append(.table(try .init(columns: columns, rows: rows)))
    }
}

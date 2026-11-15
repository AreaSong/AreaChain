import CoreContracts
import Domain
import Foundation
import SwiftSoup

enum CoreClipboardRichHTMLTable {
    static func append(_ table: Element, walker: CoreClipboardRichHTMLWalk, depth: Int) throws {
        var rows: [[String]] = []
        try collect(table, walker: walker, depth: depth, rows: &rows)
        guard let count = rows.first?.count, count > 0, rows.allSatisfy({ $0.count == count }), !walker.state.blocked else {
            if !walker.state.blocked { walker.state.issue(.tableSpan, walker.location(table), blocking: true) }; return
        }
        let columns = (0..<count).map { _ in TableColumnID.fresh() }
        let values = rows.map { values in DocumentTableRow(id: .fresh(), cells: zip(columns, values).map { .init(column: $0.0, text: $0.1) }) }
        try walker.state.append(.table(try .init(columns: columns, rows: values)))
    }
    private static func collect(_ parent: Element, walker: CoreClipboardRichHTMLWalk, depth: Int, rows: inout [[String]]) throws {
        guard walker.state.visit(depth: depth), rows.count <= 200 else { walker.state.issue(.budget, "table.rows"); return }
        for node in parent.getChildNodes() {
            guard walker.state.visit(depth: depth + 1) else { return }
            if let text = node as? TextNode, text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let element = node as? Element else { walker.state.issue(.unknownFeature, "table.child"); continue }
            walker.inspect(element)
            switch element.tagName() {
            case "thead", "tbody", "tfoot": try collect(element, walker: walker, depth: depth + 1, rows: &rows)
            case "tr":
                guard rows.count < 200 else { walker.state.issue(.budget, "table.rows"); return }
                var cells: [String] = []
                for cell in element.getChildNodes() {
                    guard walker.state.visit(depth: depth + 2) else { return }
                    if let text = cell as? TextNode, text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    guard let entry = cell as? Element, ["td", "th"].contains(entry.tagName()) else {
                        walker.state.issue(.unknownFeature, "table.cell"); continue
                    }
                    walker.inspect(entry)
                    if entry.tagName() == "th" { walker.state.issue(.inlineFormatting, walker.location(entry)) }
                    for attribute in ["colspan", "rowspan"] where entry.hasAttr(attribute) {
                        if try entry.attr(attribute) != "1" { walker.state.issue(.tableSpan, walker.location(entry) + "@" + attribute, blocking: true) }
                    }
                    cells.append(try walker.inline(entry, depth: depth + 1))
                }
                guard cells.count <= 100 else { walker.state.issue(.budget, "table.columns"); return }; rows.append(cells)
            default: walker.state.issue(.nestedStructure, walker.location(element), blocking: true)
            }
        }
    }
}

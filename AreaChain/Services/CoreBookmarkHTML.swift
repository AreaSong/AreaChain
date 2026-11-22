import Domain
import Foundation
import SwiftSoup

struct CoreBookmarkHTML: Sendable {
    enum Part: Sendable {
        case text(ContentBlock.Content)
        case image(source: String?, alt: String)
    }

    let parts: [Part]
    let omittedInteractiveContent: Bool

    static func read(_ page: CoreBookmarkFetched) throws -> Self {
        guard page.bytes.count <= CoreBookmarkOfflineBudget.document,
              let text = String(data: page.bytes, encoding: .utf8) else { throw BookmarkOfflineError.unsupportedResponse }
        let fields = page.mediaType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let media = fields.first, fields.dropFirst().allSatisfy({ !$0.hasPrefix("charset") || utf8($0) }) else {
            throw BookmarkOfflineError.unsupportedResponse
        }
        if media == "text/plain" {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BookmarkOfflineError.noReadableBody }
            return .init(parts: [.text(.paragraph(text))], omittedInteractiveContent: false)
        }
        guard media == "text/html" || media == "application/xhtml+xml" else { throw BookmarkOfflineError.unsupportedResponse }
        let document = try SwiftSoup.parse(text)
        let selection = try selection(in: document)
        for declaration in selection.charsets where !Self.utf8("charset=" + declaration.lowercased()) {
            throw BookmarkOfflineError.unsupportedResponse
        }
        guard let content = selection.article ?? selection.main ?? document.body() else { throw BookmarkOfflineError.noReadableBody }
        var walk = CoreBookmarkHTMLWalk(interactive: selection.interactive)
        try walk.visit(content)
        try walk.flush()
        guard walk.parts.contains(where: Self.isReadable) else { throw BookmarkOfflineError.noReadableBody }
        return .init(parts: walk.parts, omittedInteractiveContent: walk.interactive)
    }

    private static func isReadable(_ part: Part) -> Bool {
        switch part {
        case .image: false
        case .text(.table(let table)): table.rows.contains { $0.cells.contains { !$0.text.isEmpty } }
        case .text: true
        }
    }

    private static func utf8(_ field: String) -> Bool {
        let parts = field.split(separator: "=", maxSplits: 1)
        guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "charset" else { return false }
        let name = parts[1].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
        return name == "utf-8" || name == "utf8"
    }

    private struct Selection {
        var article: Element?
        var main: Element?
        var charsets: [String] = []
        var interactive = false
    }

    private static func selection(in document: Document) throws -> Selection {
        var nodes: [(Node, Int)] = [(document, 0)], count = 0, result = Selection()
        while let (node, depth) = nodes.popLast() {
            try Task.checkCancellation()
            count += 1
            guard depth <= 64, count + nodes.count <= CoreBookmarkOfflineBudget.documentNodes else { throw BookmarkOfflineError.budgetExceeded }
            if let element = node as? Element {
                switch element.tagName() {
                case "article": if result.article == nil { result.article = element }
                case "main": if result.main == nil { result.main = element }
                case "meta" where element.hasAttr("charset"): result.charsets.append(try element.attr("charset"))
                case "script", "iframe", "form", "object", "embed", "video", "audio", "base": result.interactive = true
                default: break
                }
            }
            let children = node.getChildNodes()
            guard count + nodes.count + children.count <= CoreBookmarkOfflineBudget.documentNodes else { throw BookmarkOfflineError.budgetExceeded }
            nodes.append(contentsOf: children.reversed().map { ($0, depth + 1) })
        }
        return result
    }
}

private struct CoreBookmarkHTMLWalk {
    var parts: [CoreBookmarkHTML.Part] = []
    var interactive: Bool
    private var text = ""
    private var imageCount = 0

    init(interactive: Bool) { self.interactive = interactive }

    mutating func visit(_ node: Node) throws {
        try Task.checkCancellation()
        if let value = node as? TextNode { text += value.getWholeText(); return }
        guard let element = node as? Element, !element.hasAttr("hidden") else { return }
        let tag = element.tagName()
        if Self.ignored.contains(tag) { return }
        switch tag {
        case "img":
            try flush()
            imageCount += 1
            guard imageCount <= CoreBookmarkOfflineBudget.observedImages else { throw BookmarkOfflineError.budgetExceeded }
            let address = try element.attr("src"), alt = try element.attr("alt")
            try append(.image(source: address.isEmpty ? nil : address, alt: String(alt.prefix(512))))
        case "br": text += " "
        case "table":
            try flush()
            if let table = try Self.table(element) { try append(.text(.table(table))) }
            else { interactive = true; try children(element); try flush() }
        default:
            let block = Self.boundary.contains(tag)
            if block { try flush() }
            try children(element)
            if block { try flush(tag: tag) }
        }
    }

    private mutating func children(_ element: Element) throws {
        for child in element.getChildNodes() { try visit(child) }
    }

    mutating func flush(tag: String = "p") throws {
        let value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = ""
        guard !value.isEmpty else { return }
        if let level = tag.first == "h" ? Int(tag.dropFirst()) : nil, (1...6).contains(level) {
            try append(.text(.heading(level: level, text: value)))
        } else if tag == "blockquote" { try append(.text(.quote(value))) }
        else if tag == "li" { try append(.text(.listItem(marker: .bullet, text: value))) }
        else { try append(.text(.paragraph(value))) }
    }

    private mutating func append(_ part: CoreBookmarkHTML.Part) throws {
        guard parts.count < CoreBookmarkOfflineBudget.blocks else { throw BookmarkOfflineError.budgetExceeded }
        parts.append(part)
    }

    private static func table(_ element: Element) throws -> DocumentTable? {
        guard try element.select("table, img, script, iframe, form, object, embed, video, audio").array().allSatisfy({ $0 === element }) else {
            return nil
        }
        let rows = try element.select("tr").array()
        guard (1...200).contains(rows.count) else { return nil }
        var values: [[String]] = []
        for row in rows {
            let cells = row.children().array()
            guard (1...100).contains(cells.count), cells.allSatisfy({ ["th", "td"].contains($0.tagName()) }) else { return nil }
            for cell in cells {
                for attribute in ["rowspan", "colspan"] where cell.hasAttr(attribute) {
                    if try cell.attr(attribute) != "1" { return nil }
                }
            }
            values.append(try cells.map { try $0.text() })
        }
        guard values.allSatisfy({ $0.count == values.first?.count }) else { return nil }
        return try CoreDocumentOperations.table(rows: values)
    }

    private static let ignored: Set<String> = [
        "head", "script", "style", "noscript", "template", "iframe", "form", "object", "embed", "video", "audio", "svg", "canvas"
    ]
    private static let boundary: Set<String> = [
        "p", "div", "section", "article", "main", "header", "footer", "aside", "nav", "h1", "h2", "h3", "h4", "h5",
        "h6", "li", "blockquote", "pre", "figure", "figcaption", "tr", "td", "th"
    ]
}

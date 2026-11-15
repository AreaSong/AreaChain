import ApplicationCore
import Domain
import Foundation
import SwiftSoup

enum CoreClipboardRichHTMLDecoder {
    nonisolated static func decode(bytes: Data, mediaType: String) throws -> ClipboardRichResult {
        let state = CoreClipboardRichState("html", version: "1.swiftsoup-2.14.3.diagnostics-1")
        guard state.bounded(bytes), let decoded = CoreClipboardRichEncoding.html(bytes, state: state) else {
            return try state.result(encoding: "unknown")
        }
        let full = decoded.text.range(of: "(?is)^\\s*(?:<!--[\\s\\S]*?-->\\s*)*(?:<!doctype\\b|<html\\b|<head\\b|<body\\b)", options: .regularExpression) != nil
        let (document, errors) = try CoreClipboardRichHTMLDiagnostics.parse(decoded.text, full: full)
        if errors.diagnosticsWereTruncated { state.issue(.budget, "html.diagnostics.truncated") }
        let optionalListEnd = try CoreClipboardRichHTMLDiagnostics.onlyOptionalListEndDiagnostics(errors,
            source: decoded.text, document: document, full: full)
        if !optionalListEnd {
            for error in errors.diagnostics {
                state.issue(.parseRepair, "html.utf8[\(error.getPosition())]:\(error.getErrorMessage())", blocking: true)
            }
        }
        let walker = CoreClipboardRichHTMLWalk(state: state)
        try walker.encodingDeclarations(document, encoding: decoded.name)
        for root in document.getChildNodes().compactMap({ $0 as? Element }) { walker.inspect(root) }
        if let head = document.head() { try walker.metadata(head, encoding: decoded.name) }
        if let body = document.body(), !state.blocked { walker.inspect(body); try walker.children(body, depth: 0) }
        return try state.result(encoding: decoded.name)
    }
}

final class CoreClipboardRichHTMLWalk {
    let state: CoreClipboardRichState
    private var ordinal = 0
    init(state: CoreClipboardRichState) { self.state = state }
    func encodingDeclarations(_ document: Document, encoding: String) throws {
        for element in try document.select("meta").array() {
            var declared: [String] = []
            if element.hasAttr("charset") { declared.append(try element.attr("charset").lowercased()) }
            if try element.attr("http-equiv").lowercased() == "content-type" {
                let content = try element.attr("content"), expression = try NSRegularExpression(pattern: "(?i)charset\\s*=\\s*[\"']?([a-z0-9_-]+)")
                for match in expression.matches(in: content, range: NSRange(content.startIndex..., in: content)) {
                    if let range = Range(match.range(at: 1), in: content) { declared.append(String(content[range]).lowercased()) }
                }
            }
            let allowed = encoding == "utf-16le-bom" ? ["utf-16", "utf-16le"] :
                (encoding == "utf-16be-bom" ? ["utf-16", "utf-16be"] : ["utf-8", "utf8"])
            for name in declared where !allowed.contains(name) { state.issue(.invalidEncoding, "meta.charset=" + name) }
        }
    }
    func metadata(_ head: Element, encoding: String) throws {
        for node in head.getChildNodes() {
            guard let element = node as? Element else { continue }
            if element.tagName() == "meta" {
                continue
            }
            if element.tagName() == "title" { continue }
            inspect(element)
        }
    }
    func children(_ element: Element, depth: Int) throws {
        var run: [Node] = []
        func flush() throws {
            guard !run.isEmpty else { return }
            let text = try inlineNodes(run, depth: depth + 1)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try state.append(.paragraph(text)) }
            run = []
        }
        for node in element.getChildNodes() {
            if node is TextNode || (node as? Element).map({ Self.inlineTags.contains($0.tagName()) || ["img", "br"].contains($0.tagName()) }) == true {
                run.append(node)
            } else { try flush(); try walk(node, depth: depth + 1) }
        }
        try flush()
    }
    private func walk(_ node: Node, depth: Int) throws {
        guard state.visit(depth: depth) else { return }; ordinal += 1
        if let text = node as? TextNode {
            let value = text.getWholeText()
            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try state.append(.paragraph(value)) }
            return
        }
        guard let element = node as? Element else {
            if node.nodeName() != "#comment" { state.issue(.unknownFeature, node.nodeName()) }; return
        }
        let tag = element.tagName().lowercased(); inspect(element)
        guard !state.blocked else { return }
        switch tag {
        case "div", "section", "article", "main", "header", "footer", "nav", "aside", "body": try children(element, depth: depth)
        case "p": try state.append(.paragraph(try inline(element, depth: depth)))
        case "h1", "h2", "h3", "h4", "h5", "h6": try state.append(.heading(level: Int(tag.dropFirst())!, text: inline(element, depth: depth)))
        case "blockquote": try quote(element, depth: depth)
        case "pre": try state.append(.code(language: nil, text: inline(element, depth: depth, codeContainer: true)))
        case "ul", "ol": try list(element, depth: depth, nested: false)
        case "table": try CoreClipboardRichHTMLTable.append(element, walker: self, depth: depth)
        case "script", "style", "iframe", "link", "meta": break
        case "br": try state.append(.paragraph("\n"))
        case "hr": state.issue(.layout, location(element))
        default:
            if Self.inlineTags.contains(tag) { try state.append(.paragraph(try inline(element, depth: depth))) }
            else { state.issue(.unknownFeature, location(element)) }
        }
    }
    func inline(_ element: Element, depth: Int, skipLists: Bool = false, codeContainer: Bool = false) throws -> String {
        try inlineNodes(element.getChildNodes(), depth: depth, skipLists: skipLists, codeContainer: codeContainer)
    }
    private func inlineNodes(_ nodes: [Node], depth: Int, skipLists: Bool = false, codeContainer: Bool = false) throws -> String {
        var output = ""
        for node in nodes {
            guard state.visit(depth: depth + 1) else { break }
            if let text = node as? TextNode { output += text.getWholeText(); continue }
            guard let child = node as? Element else { if node.nodeName() != "#comment" { state.issue(.unknownFeature, node.nodeName()) }; continue }
            let tag = child.tagName().lowercased(); inspect(child, codeContainer: codeContainer)
            if tag == "br" { output += "\n" }
            else if tag == "img" { output += try child.attr("alt") }
            else if ["ul", "ol"].contains(tag) {
                if !skipLists { output += try inlineList(child, depth: depth + 1) }
            }
            else if Self.inlineTags.contains(tag) { output += try inline(child, depth: depth + 1, codeContainer: codeContainer) }
            else if ["p", "div", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "pre"].contains(tag) {
                state.issue(.nestedStructure, location(child)); output += try inline(child, depth: depth + 1) + "\n"
            }
            else if ["script", "style", "iframe"].contains(tag) { continue }
            else { state.issue(.nestedStructure, location(child), blocking: true) }
            guard output.utf8.count <= CoreClipboardRichState.maximumBytes else { state.issue(.budget, "inline.text"); break }
        }
        return output
    }
    private func inlineList(_ element: Element, depth: Int) throws -> String {
        guard state.visit(depth: depth) else { return "" }
        state.issue(.nestedStructure, location(element))
        var values: [String] = [], number = 1
        for node in element.getChildNodes() {
            if let text = node as? TextNode, text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let child = node as? Element, child.tagName() == "li" else { state.issue(.unknownFeature, "inline-list.child"); continue }
            inspect(child)
            let marker = element.tagName() == "ol" ? "\(number). " : "• "
            values.append(marker + (try inline(child, depth: depth + 1))); number += 1
        }
        return values.joined(separator: "\n")
    }
    private func quote(_ element: Element, depth: Int) throws {
        var run: [Node] = []
        func flush() throws {
            guard !run.isEmpty else { return }
            let text = try inlineNodes(run, depth: depth + 1)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try state.append(.quote(text)) }; run = []
        }
        for node in element.getChildNodes() {
            if let block = node as? Element, block.tagName() == "p" {
                try flush(); inspect(block); try state.append(.quote(try inline(block, depth: depth + 1)))
            } else { run.append(node) }
        }
        try flush()
    }
    private func list(_ element: Element, depth: Int, nested: Bool) throws {
        guard state.visit(depth: depth) else { return }
        if nested { state.issue(.nestedStructure, location(element)) }
        var number = try element.hasAttr("start") ? Int(element.attr("start")) : 1
        for node in element.getChildNodes() {
            if let text = node as? TextNode, text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let child = node as? Element, child.tagName() == "li" else { state.issue(.unknownFeature, "list.child"); continue }
            inspect(child)
            if child.hasAttr("value") { number = try Int(child.attr("value")) }
            guard let ordinal = number, ordinal > 0, ordinal < Int.max else { state.issue(.unknownFeature, "list.number"); return }
            let marker: DocumentListMarker = element.tagName() == "ol" ? .numbered(ordinal) : .bullet
            try state.append(.listItem(marker: marker, text: inline(child, depth: depth + 1, skipLists: true))); number = ordinal + 1
            for nestedList in child.getChildNodes().compactMap({ $0 as? Element }).filter({ ["ul", "ol"].contains($0.tagName()) }) {
                try list(nestedList, depth: depth + 1, nested: true)
            }
        }
    }
    func inspect(_ element: Element, codeContainer: Bool = false) {
        let tag = element.tagName().lowercased()
        if ["script", "iframe"].contains(tag) { state.issue(.activeContent, location(element)) }
        if tag == "style" { state.issue(.unknownFeature, location(element)) }
        if tag == "img" { state.issue(.image, location(element)) }
        if tag == "a", element.hasAttr("href") { state.issue(.hyperlink, location(element)) }
        if ["b", "strong", "i", "em", "u", "s", "del", "mark", "small", "sub", "sup", "font"].contains(tag) {
            state.issue(.inlineFormatting, location(element))
        }
        if tag == "code", !codeContainer { state.issue(.inlineFormatting, location(element)) }
        for attribute in element.getAttributes()?.asList() ?? [] {
            let key = attribute.getKey().lowercased()
            if key.hasPrefix("on") { state.issue(.activeContent, location(element) + "@" + key); continue }
            if ["href", "src", "alt", "start", "value", "colspan", "rowspan", "charset", "http-equiv", "content"].contains(key) { continue }
            if ["class", "style", "color", "size", "face"].contains(key) { state.issue(.inlineFormatting, location(element) + "@" + key) }
            else if ["id", "title", "lang", "dir", "width", "height", "align", "border", "cellpadding", "cellspacing"].contains(key) {
                state.issue(.layout, location(element) + "@" + key)
            } else { state.issue(.unknownFeature, location(element) + "@" + key) }
        }
    }
    func location(_ element: Element) -> String { "html[\(ordinal)]:<\(element.tagName())>" }
    private static let inlineTags: Set<String> = [
        "span", "a", "b", "strong", "i", "em", "u", "s", "del", "mark", "small", "sub", "sup", "font", "code", "kbd", "samp", "var", "abbr"
    ]
}

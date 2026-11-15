import Foundation
import SwiftSoup

enum CoreClipboardRichHTMLDiagnostics {
    static func parse(_ source: String, full: Bool, limit: Int = 128) throws -> (Document, ParseErrorList) {
        let parser = Parser.htmlParser().setTrackErrors(limit)
        let document = try full ? parser.parseInput(source, "") : parser.parseBodyFragmentInput(source)
        return (document, parser.getErrors())
    }
    /// li的结束标签在下个li或父列表结束时可省略；诊断是否无害仍须另次解析和完整DOM等价共同证明。
    static func onlyOptionalListEndDiagnostics(_ errors: ParseErrorList, source: String, document: Document, full: Bool) throws -> Bool {
        guard !errors.diagnostics.isEmpty, !errors.diagnosticsWereTruncated else { return false }
        var bytes = [UInt8](source.utf8), insertions: [Int] = []
        for error in errors.diagnostics {
            guard error.getErrorMessage() == "Unexpected token [EndTag] when in state [InBody]" else { return false }
            let end = error.getPosition()
            guard end > 0, end <= bytes.count, bytes[end - 1] == 62,
                  let start = bytes[..<end].lastIndex(of: 60), let token = String(bytes: bytes[start..<end], encoding: .utf8),
                  token.range(of: "(?i)^</(?:ul|ol)\\s*>$", options: .regularExpression) != nil else { return false }
            insertions.append(start)
        }
        for position in Set(insertions).sorted(by: >) { bytes.insert(contentsOf: Array("</li>".utf8), at: position) }
        let (expanded, diagnostics) = try parse(String(decoding: bytes, as: UTF8.self), full: full)
        guard diagnostics.diagnosticCount == 0, !diagnostics.diagnosticsWereTruncated,
              let first = fingerprint(document), let second = fingerprint(expanded) else { return false }
        return first == second
    }
    private static func fingerprint(_ root: Node) -> Data? {
        var result = Data(), pending: [(Node, Int)] = [(root, 0)], count = 0
        func append(_ value: String) { result.append(contentsOf: "\(value.utf8.count):".utf8); result.append(contentsOf: value.utf8) }
        while let (node, depth) = pending.popLast() {
            count += 1
            guard count <= CoreClipboardRichState.maximumNodes, depth <= CoreClipboardRichState.maximumDepth else { return nil }
            append("node"); append(node.nodeName()); append(String(node.getChildNodes().count))
            if let text = node as? TextNode { append(text.getWholeText()) }
            else if let data = node as? DataNode { append(data.getWholeData()) }
            else if let comment = node as? Comment { append(comment.getData()) }
            for attribute in (node.getAttributes()?.asList() ?? []).sorted(by: { $0.getKey() < $1.getKey() }) {
                append(attribute.getKey()); append(attribute.getValue())
            }
            for child in node.getChildNodes().reversed() { pending.append((child, depth + 1)) }
        }
        return result
    }
}

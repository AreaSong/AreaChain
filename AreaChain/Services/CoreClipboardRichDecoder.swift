import ApplicationCore
import Domain
import Foundation

enum CoreClipboardRichDecoder {
    nonisolated static func decode(bytes: Data, mediaType: String) throws -> ClipboardRichResult {
        switch mediaType {
        case "text/html": return try CoreClipboardRichHTMLDecoder.decode(bytes: bytes, mediaType: mediaType)
        case "application/rtf", "text/rtf": return try CoreClipboardRichRTFDecoder.decode(bytes: bytes, mediaType: mediaType)
        default:
            let state = CoreClipboardRichState("unsupported", version: "1")
            state.issue(.unknownFeature, mediaType)
            return try state.result(encoding: "unknown")
        }
    }
}

/// 转换预算不限制原件归档；超预算总是阻断，不能以截断输出冒作完整正文。
final class CoreClipboardRichState {
    static let maximumBytes = 2 * 1024 * 1024
    static let maximumNodes = 10_000
    static let maximumDepth = 64
    let format: String
    let version: String
    private(set) var blocks: [ContentBlock] = []
    private(set) var issues: [ClipboardRichIssue] = []
    private var textBytes = 0
    private var nodes = 0
    var blocked: Bool { issues.contains(where: \.blocking) }
    init(_ format: String, version: String) { self.format = format; self.version = version }
    func issue(_ kind: ClipboardRichIssueKind, _ detail: String, blocking: Bool = false) {
        if issues.count >= 256 {
            if !issues.contains(where: { $0.kind == .budget }) {
                issues.append(.init(id: format + ".budget.256", kind: .budget, detail: "issues>256"))
            }
            return
        }
        issues.append(.init(id: format + "." + kind.rawValue + "." + String(issues.count), kind: kind, detail: detail, blocking: blocking))
    }
    func visit(depth: Int) -> Bool {
        nodes += 1
        guard depth <= Self.maximumDepth, nodes <= Self.maximumNodes else { issue(.budget, "depth/nodes"); return false }
        return !blocked
    }
    func append(_ content: ContentBlock.Content) throws {
        let bytes: Int
        switch content {
        case .paragraph(let text), .heading(_, let text), .quote(let text), .listItem(_, let text), .code(_, let text): bytes = text.utf8.count
        case .table(let table): bytes = table.rows.reduce(0) { $0 + $1.cells.reduce(0) { $0 + $1.text.utf8.count } }
        case .reference: issue(.unknownFeature, "reference-from-parser"); return
        }
        guard blocks.count < 1000, textBytes + bytes <= Self.maximumBytes else { issue(.budget, "blocks/text"); return }
        textBytes += bytes; blocks.append(try .init(id: .fresh(), content: content))
    }
    func result(encoding: String) throws -> ClipboardRichResult {
        try .init(converterID: "areachain.rich." + format, converterVersion: version, encoding: encoding, blocks: blocks, issues: issues)
    }
    func bounded(_ bytes: Data) -> Bool {
        guard !bytes.isEmpty, bytes.count <= Self.maximumBytes else { issue(.budget, "input-bytes"); return false }; return true
    }
}

enum CoreClipboardRichEncoding {
    static func html(_ bytes: Data, state: CoreClipboardRichState) -> (text: String, name: String)? {
        let encoding: String.Encoding, prefix: Int, name: String
        if bytes.starts(with: [0xff, 0xfe]) { encoding = .utf16LittleEndian; prefix = 2; name = "utf-16le-bom" }
        else if bytes.starts(with: [0xfe, 0xff]) { encoding = .utf16BigEndian; prefix = 2; name = "utf-16be-bom" }
        else { encoding = .utf8; prefix = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0; name = "utf-8" }
        let payload = bytes.dropFirst(prefix)
        guard let text = String(data: payload, encoding: encoding), text.data(using: encoding) == payload,
              !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            state.issue(.invalidEncoding, "html:BOM/UTF8-roundtrip"); return nil
        }
        return (text, name)
    }
}

import AppKit
import ApplicationCore
import Domain
import Foundation

enum CoreClipboardRichRTFDecoder {
    nonisolated static func decode(bytes: Data, mediaType: String) throws -> ClipboardRichResult {
        let state = CoreClipboardRichState("rtf", version: "2.appkit-structures")
        guard state.bounded(bytes), CoreClipboardRichRTFScanner.inspect(bytes, state: state) else {
            return try state.result(encoding: "rtf-unknown")
        }
        let structure = CoreClipboardRichRTFStructure(bytes, state: state)
        guard !state.blocked else { return try state.result(encoding: "rtf-ansi1252-unicode") }
        let decoded: NSAttributedString
        do { decoded = try NSAttributedString(data: bytes, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) }
        catch { state.issue(.parseRepair, "rtf.data-decoder", blocking: true); return try state.result(encoding: "rtf-ansi1252-unicode") }
        guard decoded.string.utf8.count <= CoreClipboardRichState.maximumBytes, !decoded.string.contains("\u{fffd}") else {
            state.issue(.invalidEncoding, "rtf.decoded-text"); return try state.result(encoding: "rtf-ansi1252-unicode")
        }
        try CoreClipboardRichRTFBlocks(decoded: decoded, structure: structure, state: state).append()
        return try state.result(encoding: "rtf-ansi1252-unicode")
    }
}

enum CoreClipboardRichRTFLoss {
    static let columnWidths = "rtf.table.column-widths"
    static let markerSuffix = "rtf.list.marker-suffix"
    static let bulletGlyph = "rtf.list.bullet-glyph"
    static func localizationKey(_ issue: ClipboardRichIssue) -> String? {
        let labels: [String: (ClipboardRichIssueKind, String)] = [
            columnWidths: (.layout, "columnWidths"), markerSuffix: (.layout, "markerSuffix"),
            bulletGlyph: (.inlineFormatting, "bulletGlyph"),
            "rtf.list.leveljc": (.layout, "listAlignment"), "rtf.list.leveljcn": (.layout, "listAlignment"),
            "rtf.list.levelfollow": (.layout, "listSpacing")
        ]
        guard let (kind, key) = labels[issue.detail], kind == issue.kind else { return nil }
        return "clipboard.rich.rtfLoss." + key
    }
}

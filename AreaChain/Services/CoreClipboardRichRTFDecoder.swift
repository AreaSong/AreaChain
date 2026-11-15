import AppKit
import ApplicationCore
import Domain
import Foundation

enum CoreClipboardRichRTFDecoder {
    nonisolated static func decode(bytes: Data, mediaType: String) throws -> ClipboardRichResult {
        let state = CoreClipboardRichState("rtf", version: "1.appkit-data")
        guard state.bounded(bytes), CoreClipboardRichRTFScanner.inspect(bytes, state: state) else {
            return try state.result(encoding: "rtf-unknown")
        }
        let decoded: NSAttributedString
        do { decoded = try NSAttributedString(data: bytes, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) }
        catch { state.issue(.parseRepair, "rtf.data-decoder", blocking: true); return try state.result(encoding: "rtf-ansi1252-unicode") }
        guard decoded.string.utf8.count <= CoreClipboardRichState.maximumBytes, !decoded.string.contains("\u{fffd}") else {
            state.issue(.invalidEncoding, "rtf.decoded-text"); return try state.result(encoding: "rtf-ansi1252-unicode")
        }
        let text = decoded.string as NSString
        var location = 0
        while location < text.length, !state.blocked {
            guard state.visit(depth: 0) else { break }
            let range = text.paragraphRange(for: .init(location: location, length: 0))
            let value = text.substring(with: range)
            let style = decoded.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            if decoded.attribute(.attachment, at: location, effectiveRange: nil) != nil {
                state.issue(.unknownFeature, "rtf.attachment"); break
            }
            if let style, !style.textBlocks.isEmpty { state.issue(.nestedStructure, "rtf.textBlocks", blocking: true); break }
            if let style, !style.textLists.isEmpty { state.issue(.nestedStructure, "rtf.textLists", blocking: true); break }
            if let style, (1...6).contains(style.headerLevel) { try state.append(.heading(level: style.headerLevel, text: value)) }
            else { try state.append(.paragraph(value)) }
            location = NSMaxRange(range)
        }
        return try state.result(encoding: "rtf-ansi1252-unicode")
    }
}

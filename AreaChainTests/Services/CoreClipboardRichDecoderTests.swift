import AppKit
import ApplicationCore
import Domain
import Foundation
import SwiftSoup
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardRichDecoderTests {
    private func hasBlocking(_ result: ClipboardRichResult) -> Bool { result.issues.contains { $0.blocking } }
    @Test func htmlMapsRealStructureAndAcceptsLegalFragmentsAndImplicitClosingTags() throws {
        let source = "<h2>标题</h2><p>One<p>Two<ul><li>A<li>B</ul><blockquote>Q</blockquote><pre>/image **literal**</pre><table><tr><td>X<td>Y</table>"
        let output = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "text/html")
        #expect(output.issues.isEmpty)
        #expect(output.blocks.contains { if case .heading(level: 2, text: "标题") = $0.content { true } else { false } })
        #expect(output.blocks.filter { if case .listItem = $0.content { true } else { false } }.count == 2)
        #expect(output.blocks.contains { if case .quote("Q") = $0.content { true } else { false } })
        #expect(output.blocks.contains { if case .code(_, "/image **literal**") = $0.content { true } else { false } })
        #expect(output.blocks.contains { if case .table(let table) = $0.content { table.columns.count == 2 } else { false } })
    }
    @Test func vendorDiagnosticsDistinguishReachingTheLimitFromActuallyDiscardingAnError() throws {
        let parser = Parser.htmlParser().setTrackErrors(1)
        _ = try parser.parseBodyFragmentInput("</span>")
        #expect(parser.getErrors().diagnosticCount == 1 && parser.getErrors().diagnosticLimitReached)
        #expect(!parser.getErrors().diagnosticsWereTruncated)
        #expect(parser.getErrors().diagnostics[0].getPosition() >= 0)
        #expect(!parser.getErrors().diagnostics[0].getErrorMessage().isEmpty)
        _ = try parser.parseBodyFragmentInput("</span></span>")
        #expect(parser.getErrors().diagnosticsWereTruncated)
    }
    @Test func theSameEndTagDiagnosticCannotHideANonoptionalMalformedStructure() throws {
        let source = "<ul><div>A</ul>"
        let (_, diagnostics) = try CoreClipboardRichHTMLDiagnostics.parse(source, full: false)
        #expect(diagnostics.diagnostics.contains { $0.getErrorMessage() == "Unexpected token [EndTag] when in state [InBody]" })
        let output = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "text/html")
        #expect(output.issues.contains { $0.kind == .parseRepair && $0.blocking })
        for malformed in ["<ul><span>A</ul>", "<ul><div data-hint='</ul>'>A</ul>", "<ul><!-- </ul> --><div>A</ul>"] {
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(malformed.utf8), mediaType: "text/html")
            #expect(hasBlocking(result))
        }
        let nested = try CoreClipboardRichDecoder.decode(bytes: Data("<ul><li>A<ul><li>B</ul><li>C</ul>".utf8), mediaType: "text/html")
        #expect(!hasBlocking(nested))
        #expect(nested.blocks.filter { if case .listItem = $0.content { true } else { false } }.count == 3)
        for source in ["<ul title='</ul>'><li>A<li>B</ul>", "<ul><!-- </ul> --><li>A<li>B</ul>"] {
            let (document, diagnostics) = try CoreClipboardRichHTMLDiagnostics.parse(source, full: false)
            let benign = try CoreClipboardRichHTMLDiagnostics.onlyOptionalListEndDiagnostics(diagnostics, source: source, document: document, full: false)
            #expect(benign)
        }
    }
    @Test func neutralInlineAndMixedQuotePreserveAllVisibleTextAndOrder() throws {
        let first = try CoreClipboardRichDecoder.decode(bytes: Data("Hello <span>world</span>!".utf8), mediaType: "text/html")
        #expect(first.blocks.count == 1 && first.issues.isEmpty)
        #expect(first.blocks.first?.content == .paragraph("Hello world!"))
        let quote = try CoreClipboardRichDecoder.decode(bytes: Data("<blockquote>prefix<p>body</p>suffix</blockquote>".utf8), mediaType: "text/html")
        let values = quote.blocks.compactMap { block -> String? in if case .quote(let text) = block.content { text } else { nil } }
        #expect(values == ["prefix", "body", "suffix"] && !hasBlocking(quote))
    }
    @Test func listsInsideCellsAndInlineWrappersKeepTheirTextWithAnExplicitStructureLoss() throws {
        for source in ["<table><tr><td><ul><li>lost</li></ul></td></tr></table>",
                       "<ul><li>prefix<span><ul><li>deep</li></ul></span>suffix</li></ul>"] {
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "text/html")
            #expect(!hasBlocking(result))
            #expect(result.issues.contains { $0.kind == .nestedStructure })
            let texts = result.blocks.flatMap { block -> [String] in
                switch block.content {
                case .table(let table): table.rows.flatMap { $0.cells.map(\.text) }
                case .listItem(_, let text): [text]
                default: []
                }
            }.joined()
            #expect(texts.contains(source.contains("lost") ? "lost" : "deep"))
        }
    }
    @Test func inlineCodeAndDocumentAttributesAreLossesAndAllEncodingDeclarationsAreAudited() throws {
        let source = "<!doctype html><html lang=en><body style='color:red'><p><code>x</code></p></body></html>"
        let output = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "text/html")
        #expect(output.issues.contains { $0.kind == .inlineFormatting } && output.issues.contains { $0.kind == .layout })
        for declaration in ["<meta charset=windows-1252><p>x</p>", "<meta http-equiv=content-type content='text/html; charset=windows-1252'><p>x</p>"] {
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(declaration.utf8), mediaType: "text/html")
            #expect(result.issues.contains { $0.kind == .invalidEncoding && $0.blocking })
        }
        let conflict = try #require("<meta charset=utf-8><p>中文</p>".data(using: .utf16LittleEndian))
        let result = try CoreClipboardRichDecoder.decode(bytes: Data([0xff, 0xfe]) + conflict, mediaType: "text/html")
        #expect(result.issues.contains { $0.kind == .invalidEncoding && $0.blocking })
    }
    @Test func actualEmptyTableRowsAndStructuralNodeBudgetsCannotBeSilentlyExceeded() throws {
        let rows = "<table>" + String(repeating: "<tr></tr>", count: 201) + "</table>"
        let result = try CoreClipboardRichDecoder.decode(bytes: Data(rows.utf8), mediaType: "text/html")
        #expect(result.issues.contains { $0.kind == .budget && $0.blocking })
        let nodes = "<p>" + String(repeating: "<span>x</span>", count: 5100) + "</p>"
        let large = try CoreClipboardRichDecoder.decode(bytes: Data(nodes.utf8), mediaType: "text/html")
        #expect(large.issues.contains { $0.kind == .budget && $0.blocking && $0.detail == "depth/nodes" })
    }
    @Test func htmlBOMAndKnownFormattingLossRemainSeparateFromUnknownEncodingOrFeatures() throws {
        let source = "<p>中文 <strong>Bold</strong></p>"
        let payload = try #require(source.data(using: .utf16LittleEndian))
        let output = try CoreClipboardRichDecoder.decode(bytes: Data([0xff, 0xfe]) + payload, mediaType: "text/html")
        #expect(output.encoding == "utf-16le-bom")
        #expect(output.issues.contains { $0.kind == .inlineFormatting && !$0.blocking })
        let invalid = try CoreClipboardRichDecoder.decode(bytes: Data([0xff, 0x81]), mediaType: "text/html")
        #expect(invalid.issues.contains { $0.kind == .invalidEncoding && $0.blocking })
        let unknown = try CoreClipboardRichDecoder.decode(bytes: Data("<custom-widget>Text</custom-widget>".utf8), mediaType: "text/html")
        #expect(unknown.issues.contains { $0.kind == .unknownFeature && $0.blocking })
    }
    @Test func rtfUsesTheDataDecoderForUnicodeAndExplicitlyBlocksUnreviewedTokensAndObjects() throws {
        let bytes = Data("{\\rtf1\\ansi\\ansicpg1252 One\\par \\u20013?\\u25991? \\b Bold\\b0}".utf8)
        let output = try CoreClipboardRichDecoder.decode(bytes: bytes, mediaType: "application/rtf")
        #expect(!output.blocks.isEmpty && !hasBlocking(output))
        #expect(output.issues.contains { $0.kind == .inlineFormatting })
        let text = output.blocks.compactMap { block -> String? in if case .paragraph(let value) = block.content { value } else { nil } }.joined()
        #expect(text.contains("中文") && text.contains("One") && text.contains("Bold"))
        for word in ["object", "field", "unreviewedcontrol"] {
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(("{\\rtf1\\ansi\\" + word + " hidden}").utf8), mediaType: "application/rtf")
            #expect(result.issues.contains { $0.kind == .unknownFeature && $0.blocking })
            #expect(result.blocks.isEmpty)
        }
    }
    @Test func rtfRejectsExtraRootsTrailingDataVersionAndUnreviewedCharsetAndReportsKnownLayoutLoss() throws {
        for source in ["{\\rtf1 A}{\\rtf1 B}", "{\\rtf1 A}tail", "{\\rtf10 A}", "{\\rtf1\\ansi\\fcharset134 A}"] {
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "application/rtf")
            #expect(hasBlocking(result) && result.blocks.isEmpty)
        }
        let layout = try CoreClipboardRichDecoder.decode(bytes: Data("{\\rtf1\\ansi\\paperw12000\\margl1000\\deftab720 A}".utf8), mediaType: "application/rtf")
        #expect(layout.issues.contains { $0.kind == .layout } && !hasBlocking(layout))
    }
}

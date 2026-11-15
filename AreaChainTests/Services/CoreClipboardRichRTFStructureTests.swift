import AppKit
import ApplicationCore
import Domain
import Foundation
import Testing
@testable import AreaChain

enum CoreClipboardRichRTFFixtures {
    static func list(decimal: Bool, start: Int = 3) -> String {
        let template = decimal ? #"\'02\'00.;"# : #"\'01\u8226?;"#
        let numbers = decimal ? #"\'01;"# : ";"
        return #"{\rtf1\ansi\ansicpg1252{\*\listtable{\list{\listlevel\levelnfc\#(decimal ? 0 : 23)\levelstartat\#(start){\leveltext\#(template)}{\levelnumbers\#(numbers)}}\listid1}}{\*\listoverridetable{\listoverride\listid1\listoverridecount0\ls1}}\pard\ls1\ilvl0 One \u20013?\u25991?\par Two \u-10179?\u-8704?\par}"#
    }
    static let table = #"{\rtf1\ansi\ansicpg1252\trowd\cellx1000\cellx2000\pard\intbl A\par B\cell\cell\row"# +
        #"\trowd\cellx1000\cellx2000\pard\intbl\u20013?\u25991?\cell end \u-10179?\u-8704?\cell\row}"#
}

@Suite(.serialized) @MainActor
struct CoreClipboardRichRTFStructureTests {
    @Test(arguments: [false, true]) func directRTFListsKeepExplicitStartingNumbersAndUnicode(decimal: Bool) throws {
        let result = try CoreClipboardRichDecoder.decode(bytes: Data(CoreClipboardRichRTFFixtures.list(decimal: decimal).utf8), mediaType: "application/rtf")
        #expect(result.issues.isEmpty)
        #expect(result.blocks.count == 2)
        let values = result.blocks.compactMap { block -> String? in
            guard case .listItem(let marker, let text) = block.content else { return nil }
            #expect(marker == (decimal ? .numbered(text.hasPrefix("One") ? 3 : 4) : .bullet))
            return text
        }
        #expect(values == ["One 中文\n", "Two 😀\n"])
    }
    @Test func directRTFRectangleKeepsEmptyCellsMultipleParagraphsAndUnicode() throws {
        let result = try CoreClipboardRichDecoder.decode(bytes: Data(CoreClipboardRichRTFFixtures.table.utf8), mediaType: "application/rtf")
        #expect(result.issues.count == 1 && result.issues.first?.detail == "rtf.table.column-widths")
        #expect(!result.issues.contains { $0.blocking })
        let block = try #require(result.blocks.first)
        guard case .table(let table) = block.content else { Issue.record("expected editable table"); return }
        #expect(result.blocks.count == 1 && table.rows.count == 2 && table.columns.count == 2)
        #expect(table.rows.map { $0.cells.map(\.text) } == [["A\nB", ""], ["中文", "end 😀"]])
    }
    @Test func finalParagraphWithoutParAndInterruptedNumberedSequenceKeepTheirOriginalNumbers() throws {
        let input = CoreClipboardRichRTFFixtures.list(decimal: true)
            .replacingOccurrences(of: "Two ", with: "\\pard plain\\par \\pard\\ls1\\ilvl0 Two ")
            .replacingOccurrences(of: "?\\par}", with: "?}")
        let result = try CoreClipboardRichDecoder.decode(bytes: Data(input.utf8), mediaType: "application/rtf")
        #expect(result.issues.isEmpty)
        #expect(result.blocks.map(\.content) == [.listItem(marker: .numbered(3), text: "One 中文\n"),
            .paragraph("plain\n"), .listItem(marker: .numbered(4), text: "Two 😀")])
        let scoped = CoreClipboardRichRTFFixtures.list(decimal: true)
            .replacingOccurrences(of: "\\pard\\ls1", with: "\\pard{\\ls1")
            .replacingOccurrences(of: "?\\par}", with: "?}}")
        let native = try NSAttributedString(data: Data(scoped.utf8), options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        let last = native.attribute(.paragraphStyle, at: native.length - 1, effectiveRange: nil) as? NSParagraphStyle
        #expect(last?.textLists.first?.startingItemNumber == 3)
        let resultScoped = try CoreClipboardRichDecoder.decode(bytes: Data(scoped.utf8), mediaType: "application/rtf")
        #expect(resultScoped.issues.isEmpty)
        #expect(resultScoped.blocks.last?.content == .listItem(marker: .numbered(4), text: "Two 😀"))
        let trailing = try CoreClipboardRichDecoder.decode(bytes: Data((scoped + " \t\r\n").utf8), mediaType: "application/rtf")
        #expect(trailing.issues.isEmpty)
        #expect(trailing.blocks.map(\.content) == resultScoped.blocks.map(\.content))
    }
    @Test func listMetadataFallbackCompatibilityTextAndKnownLayoutAreExplicit() throws {
        let bullet = CoreClipboardRichRTFFixtures.list(decimal: false)
        for template in [#"\uc0\u8226"#, #"\uc2\u8226??"#] {
            let source = bullet.replacingOccurrences(of: #"\u8226?"#, with: template)
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "application/rtf")
            #expect(result.issues.isEmpty && result.blocks.count == 2)
        }
        let decimal = CoreClipboardRichRTFFixtures.list(decimal: true)
        let fallback = decimal.replacingOccurrences(of: "One ", with: #"{\listtext 3.\tab}One "#)
            .replacingOccurrences(of: "Two ", with: #"{\listtext 4.\tab}Two "#)
        let result = try CoreClipboardRichDecoder.decode(bytes: Data(fallback.utf8), mediaType: "application/rtf")
        #expect(result.issues.isEmpty)
        #expect(result.blocks.map(\.content) == [.listItem(marker: .numbered(3), text: "One 中文\n"),
            .listItem(marker: .numbered(4), text: "Two 😀\n")])
        for mutation in [decimal.replacingOccurrences(of: "\\levelnfc0", with: "\\levelnfc0\\levelnfcn23"),
                         decimal.replacingOccurrences(of: #"{\levelnumbers\'01;}"#, with: #"{\levelnumbers\'02;}"#),
                         fallback.replacingOccurrences(of: "3.", with: "9.")] {
            let blocked = try CoreClipboardRichDecoder.decode(bytes: Data(mutation.utf8), mediaType: "application/rtf")
            #expect(blocked.issues.contains { $0.blocking })
        }
        let layout = decimal.replacingOccurrences(of: "\\levelnfc0", with: "\\levelnfc0\\leveljc1\\leveljcn1\\levelfollow1")
        let loss = try CoreClipboardRichDecoder.decode(bytes: Data(layout.utf8), mediaType: "application/rtf")
        #expect(loss.issues.contains { $0.kind == .layout } && !loss.issues.contains { $0.blocking })
        let suffix = decimal.replacingOccurrences(of: #"\'02\'00.;"#, with: #"\'01\'00;"#)
        let punctuation = try CoreClipboardRichDecoder.decode(bytes: Data(suffix.utf8), mediaType: "application/rtf")
        #expect(punctuation.issues.contains { $0.detail == "rtf.list.marker-suffix" && !$0.blocking })
    }
    @Test func unsupportedStructureOrUnboundMetadataCannotFallThroughToPlainText() throws {
        let list = CoreClipboardRichRTFFixtures.list(decimal: true)
        for source in [list.replacingOccurrences(of: "\\ilvl0", with: "\\ilvl1"),
                       list.replacingOccurrences(of: "\\ls1}", with: "\\ls2}"),
                       list.replacingOccurrences(of: "\\levelnfc0", with: "\\levelnfc4"),
                       list.replacingOccurrences(of: "\\listoverridecount0", with: "\\listoverridecount1"),
                       CoreClipboardRichRTFFixtures.table.replacingOccurrences(of: "\\cellx1000", with: "\\clmgf\\cellx1000"),
                       CoreClipboardRichRTFFixtures.table.replacingOccurrences(of: "\\intbl", with: "\\intbl\\itap2") ] {
            let result = try CoreClipboardRichDecoder.decode(bytes: Data(source.utf8), mediaType: "application/rtf")
            #expect(result.issues.contains { $0.blocking })
            #expect(result.blocks.isEmpty)
        }
    }
}

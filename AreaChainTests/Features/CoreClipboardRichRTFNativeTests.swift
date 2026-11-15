import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreClipboardRichRTFNativeTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func originalPanelNamesColumnWidthLossAndRequiresItsExactChoiceBeforePublishing(language: String, scheme: ColorScheme) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let item = NSPasteboardItem(); item.setData(Data(CoreClipboardRichRTFFixtures.table.utf8), forType: .rtf)
        f.board.clearContents(); try #require(f.board.writeObjects([item]))
        try f.clipboard.observeOriginal(.rtf, sample: false)
        let rich = CoreClipboardRichSession(port: f.base.task.store, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { try CoreClipboardRichDecoder.decode(bytes: $0, mediaType: $1) })
        f.workspace.installClipboardRich(rich)
        let source = try #require(f.clipboard.observations.first)
        try rich.convert(source.id, title: "RTF table / 表格"); await rich.work?.value
        let row = try #require(rich.rows.first), ref = row.proposal.reference
        let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme,
            size: DaybookMetrics.Window.workspaceSize, workspace: f.workspace)
        defer { host.close() }; try await SystemPageHost.settle(host.window)
        let strings = try host.strings(identifier: "clipboard.rich.panel")
        let label = L10n.string("clipboard.rich.rtfLoss.columnWidths", locale: host.locale)
        #expect(strings.contains(label) && !strings.contains(CoreClipboardRichRTFLoss.columnWidths))
        let button = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "clipboard.accept-conversion"
        })
        #expect((button.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
        #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.isEmpty)
        rich.selections[ref] = row.proposal.lossIDs
        try await SystemPageHost.settle(host.window)
        #expect((button.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == true)
        #expect(!f.workspace.invokeRich(.accept, input: .init(request: ref, losses: row.proposal.lossIDs)))
        await rich.work?.value
        #expect(rich.verified.contains(ref))
        #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.count == 1)
    }
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func numberedAndBulletMarkersRemainVisibleInTheSharedEditorAfterTextEdits(language: String, scheme: ColorScheme) async throws {
        let support = try SettingsButtonTestSupport(); defer { support.cleanup() }
        let object = ObjectRef(library: .fresh(), object: .fresh())
        let blocks = try [ContentBlock(id: .fresh(), content: .listItem(marker: .numbered(3), text: "One 中文")),
                          ContentBlock(id: .fresh(), content: .listItem(marker: .numbered(4), text: "Two 😀")),
                          ContentBlock(id: .fresh(), content: .listItem(marker: .bullet, text: "Bullet 原文")),
                          ContentBlock(id: .fresh(), content: .listItem(marker: .checklist(false), text: "Checklist"))]
        let editor = CoreDocumentEditorSession(try .init(owner: .init(object: object, kind: .record), revision: .fresh(), blocks: blocks))
        let actions = CoreDocumentEditorActions(apply: { try? CoreDocumentOperations.apply($0, to: editor) }, save: {}, discard: {},
            insertReference: {}, changeReference: { _ in }, openReference: { _ in }, locate: { _ in }, referenceTitle: { _ in "Original" })
        for readOnly in [false, true] {
            let content = CoreDocumentEditor(editor: editor, actions: actions, readOnly: readOnly)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(DaybookSpacing.md)
                .background(DaybookPalette.fill.page)
            let window = support.window(content, locale: language, scheme: scheme, size: .init(width: 640, height: 620))
            defer { window.close() }; try await SystemPageHost.settle(window)
            for (index, marker) in ["3.", "4.", "•"].enumerated() {
                let id = "content.list.marker." + blocks[index].id.rawValue.uuidString
                let nodes = SettingsButtonTestSupport.elements(window.contentView)
                let found = nodes.first {
                    SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
                }
                if found == nil {
                    let dump = nodes.map { node in
                        ["accessibilityRole", "accessibilityIdentifier", "accessibilityLabel", "accessibilityValue"].map {
                            String(describing: SettingsButtonTestSupport.value(node, $0))
                        }.joined(separator: " | ")
                    }.joined(separator: "\n")
                    Attachment.record(Data(dump.utf8), named: "rtf-marker-ax-" + language + ".txt")
                }
                let node = try #require(found)
                let label = SettingsButtonTestSupport.value(node, "accessibilityLabel") as? String
                let value = SettingsButtonTestSupport.value(node, "accessibilityValue") as? String
                #expect(label == marker || value == marker)
                let frame = try SettingsButtonTestSupport.frame(node, in: window)
                #expect(frame.width > 0 && frame.minX >= -1 && frame.maxX <= window.contentLayoutRect.width + 1)
            }
            if !readOnly {
                try CoreDocumentOperations.apply(.setText(blocks[0].id, "edited 中文"), to: editor)
                #expect(editor.document.blocks[0].content == .listItem(marker: .numbered(3), text: "edited 中文"))
            }
            if readOnly, (language == "en" && scheme == .light) || (language == "zh-Hans" && scheme == .dark) {
                let view = try #require(window.contentView)
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                Attachment.record(data, named: "rtf-list-markers-" + language + ".png")
            }
        }
    }
}

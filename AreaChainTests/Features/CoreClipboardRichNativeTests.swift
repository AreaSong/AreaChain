import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreClipboardRichNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func freshAcceptedChoicesStayCheckedAndRecoveryActionsFitTheOriginalPage(language: String, scheme: ColorScheme) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let original = try installRichHTML(f, bytes: Data("<h1>Preview</h1><p><b>Bold</b> literal</p>".utf8))
        let source = try #require(f.clipboard.observations.first)
        try original.convert(source.id, title: "Rich / 转换"); await original.work?.value
        let proposal = try #require(original.rows.first?.proposal)
        try #require(!proposal.isBlocked && !proposal.lossIDs.isEmpty)
        try original.accept(proposal.reference, lossIDs: proposal.lossIDs); await original.work?.value
        let fresh = CoreClipboardRichSession(port: f.base.task.store, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { _, _ in throw CoreClipboardFailure.unavailable })
        f.workspace.installClipboardRich(fresh); try fresh.reload(); await fresh.work?.value
        #expect(fresh.selections.isEmpty && fresh.rows.first?.acceptedLossIDs == proposal.lossIDs)
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }; try await SystemPageHost.settle(host.window)
            let strings = try host.strings(identifier: "clipboard.rich.panel")
            #expect(strings.contains("Rich / 转换"))
            #expect(strings.contains(proposal.reference.request.rawValue.uuidString))
            #expect(strings.contains(proposal.reference.invocation.rawValue.uuidString))
            #expect(strings.contains(L10n.string("clipboard.rich.issue.inlineFormatting", locale: host.locale)))
            for issue in proposal.result.issues {
                #expect(!strings.contains(issue.detail))
                let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                    SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "clipboard.rich.loss." + issue.id
                })
                #expect((SettingsButtonTestSupport.value(node, "accessibilityValue") as? NSNumber)?.boolValue == true)
                #expect((node.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
            }
            for id in ["clipboard.conversion-resolve", "clipboard.conversion-retry", "clipboard.open-conversion"] {
                let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                    SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
                })
                let frame = try SettingsButtonTestSupport.frame(node, in: host.window)
                #expect(frame.width > 0 && frame.minX >= -1 && frame.maxX <= host.window.contentLayoutRect.width + 1)
            }
            let page = try host.strings(identifier: "clipboard.retention.panel")
            #expect(page.contains(L10n.string("clipboard.original.scope", locale: host.locale)))
            if language == "en", scheme == .light, !minimum { try host.attachPNG("rich-accepted-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("rich-accepted-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreClipboardRichNativeInputTests {
    @Test func unpublishedTableLocationsAreDisabledButExistingConsumersKeepTheirDefaultNavigation() async throws {
        let support = try SettingsButtonTestSupport(); defer { support.cleanup() }
        let object = ObjectRef(library: .fresh(), object: .fresh()), row = TableRowID.fresh(), column = TableColumnID.fresh()
        let table = try DocumentTable(columns: [column], rows: [.init(id: row, cells: [.init(column: column, text: "Cell 原文")])])
        let block = try ContentBlock(id: .fresh(), content: .table(table))
        let document = try ContentDocument(owner: .init(object: object, kind: .record), revision: .fresh(), blocks: [block])
        for allowed in [false, true] {
            let editor = CoreDocumentEditorSession(document)
            var positions: [BodyLocation.Position] = []
            let actions = CoreDocumentEditorActions(apply: { _ in }, save: {}, discard: {}, insertReference: {}, changeReference: { _ in },
                openReference: { _ in }, locate: { positions.append($0) }, referenceTitle: { _ in "Original" })
            let content = allowed
                ? AnyView(CoreDocumentEditor(editor: editor, actions: actions, readOnly: true))
                : AnyView(CoreDocumentEditor(editor: editor, actions: actions, readOnly: true, allowsLocationOpen: false))
            let window = support.window(content, size: .init(width: 640, height: 480)); defer { window.close() }
            try await NativeSyntaxUI.prepareFocus(in: window); try await SystemPageHost.settle(window)
            let id = "content.table.location." + row.rawValue.uuidString + "." + column.rawValue.uuidString
            let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
            })
            #expect((node.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == allowed)
            if allowed {
                try await SettingsButtonTestSupport.click(node, in: window)
                #expect(positions == [.tableCell(block: block.id, row: row, column: column)])
            } else {
                let selector = NSSelectorFromString("accessibilityPerformPress")
                if node.responds(to: selector) { _ = node.perform(selector) }
                #expect(positions.isEmpty)
            }
        }
    }
}

import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreClipboardNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func retainedMappingsRemainInTheExistingClipboardRoute(language: String, scheme: ColorScheme) async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.observe(); try f.clipboard.retain(try #require(f.clipboard.observations.first?.id), name: "Retained / 已保留")
        await f.clipboard.work?.value
        let fresh = CoreClipboardSession(port: f.base.task.store, library: f.base.task.library,
            commandBuffer: f.base.task.session.commandBuffer, reader: f.reader)
        try fresh.reload(); await fresh.work?.value
        let workspace = CoreWorkspaceSession(tasks: f.base.task.session, records: f.base.records, objects: f.base.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: f.base.resources, clipboard: fresh)
        workspace.navigation.selectedTab = .clipboard
        let row = try #require(fresh.retentions.first)
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme, size: size, workspace: workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let strings = try host.strings(identifier: "clipboard.retention.panel")
            #expect(strings.contains("Retained / 已保留"))
            #expect(strings.contains(row.input.reference.request.rawValue.uuidString))
            #expect(strings.contains(row.input.reference.invocation.rawValue.uuidString))
            #expect(strings.contains(L10n.string("clipboard.retention.unverified", locale: host.locale)))
            #expect(try host.strings(role: "AXButton").contains(L10n.string("clipboard.retention.action.resolve", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds"], in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("clipboard-retention-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("clipboard-retention-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreClipboardNativeInputTests {
    @Test func nameMarkedTextAndUndoStayLocalUntilTheExplicitRetainButton() async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.observe(); f.clipboard.name = "Clipboard input"
        let host = try CoreTaskNativeHost(data: f.base.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window); try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.stringValue == "Clipboard input" })
        try await SettingsButtonTestSupport.reveal(field, in: host.window); try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        _ = field.performKeyEquivalent(with: try host.returnEvent(command: true))
        #expect(editor.hasMarkedText() && f.clipboard.work == nil)
        editor.unmarkText(); try await SystemPageHost.settle(host.window)
        let baseline = editor.string, undo = try #require(editor.undoManager)
        undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText(" typed", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try await SystemPageHost.settle(host.window)
        #expect(f.clipboard.name == baseline + " typed")
        undo.undo(); try await SystemPageHost.settle(host.window); #expect(f.clipboard.name == baseline)
        undo.redo(); try await SystemPageHost.settle(host.window)
        let button = try SettingsButtonTestSupport.button("clipboard.retain", in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window); await f.clipboard.work?.value
        let saved = try f.base.task.store.listResources(limit: 10)
        #expect(saved.items.count == 1 && saved.items.first?.metadata.name == baseline + " typed")
    }
}

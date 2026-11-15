import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreClipboardTextNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func literalTextAndRecordRecoveryUseTheExistingClipboardPage(language: String, scheme: ColorScheme) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let literal = "  Native literal 原文\n\n/record create never-run\n# **Markdown**  \n"
        let snapshot = try f.observe(literal)
        try f.records.retain(snapshot, title: "Retained text / 保留原文"); await f.records.work?.value
        try f.records.reload(); await f.records.work?.value
        let row = try #require(f.records.rows.first)
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let strings = try host.strings(identifier: "clipboard.retention.panel")
            #expect(strings.contains(literal))
            #expect(strings.contains(L10n.string("clipboard.retention.action.retain-record", locale: host.locale)))
            let mappings = try host.strings(identifier: "clipboard.text.mappings")
            #expect(mappings.contains("Retained text / 保留原文"))
            #expect(mappings.contains(row.input.reference.request.rawValue.uuidString))
            #expect(mappings.contains(row.input.reference.invocation.rawValue.uuidString))
            #expect(mappings.contains(L10n.string("clipboard.retention.unverified", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds"], in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("clipboard-text-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("clipboard-text-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreClipboardTextNativeInputTests {
    @Test func nativeTitleInputRemainsLocalUntilExplicitRecordRetention() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let literal = "  Native input 原文\n\n/task create never-execute\n**literal**  \n"
        _ = try f.observe(literal); f.clipboard.name = "Native text title"
        let host = try CoreTaskNativeHost(data: f.base.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window); try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.stringValue == "Native text title" })
        try await SettingsButtonTestSupport.reveal(field, in: host.window); try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        _ = field.performKeyEquivalent(with: try host.returnEvent(command: true))
        #expect(editor.hasMarkedText() && f.records.work == nil)
        editor.unmarkText(); try await SystemPageHost.settle(host.window)
        let baseline = editor.string, undo = try #require(editor.undoManager)
        undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText(" typed", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try await SystemPageHost.settle(host.window); #expect(f.clipboard.name == baseline + " typed")
        undo.undo(); try await SystemPageHost.settle(host.window); #expect(f.clipboard.name == baseline)
        undo.redo(); try await SystemPageHost.settle(host.window)
        let button = try SettingsButtonTestSupport.button("clipboard.retain-record", in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window); await f.records.work?.value
        let rows = try f.base.task.store.listRecords(limit: 10, after: nil).items
        #expect(rows.count == 1 && rows.first?.metadata.title == baseline + " typed")
        #expect(Data(try CoreClipboardTextFixture.text(try #require(rows.first)).utf8) == Data(literal.utf8))
        #expect(try f.base.task.store.listTasks(limit: 10, after: nil).items.isEmpty)
    }
}

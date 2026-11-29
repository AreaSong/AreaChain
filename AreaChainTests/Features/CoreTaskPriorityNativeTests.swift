import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskPriorityNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeCommandAndBothDetailControlsShareTheSamePriority(language: String) async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize)
        defer { host.close() }
        let command = language == "en" ? "/task create \"Synthetic priority\" --priority p3" : "/事项 新建 \"Synthetic priority\" --priority p3"
        try await submit(command, host: host)
        let item = try f.store.readTarget(.name("Synthetic priority"))
        #expect(item.definition.priority == .urgent && f.session.commandDraft.isEmpty)
        f.session.beginEditing(item)
        try await SystemPageHost.settle(host.window)
        try await tap("core.task.priority.important", host: host)
        let both = try f.store.readTask(item.occurrence.reference)
        #expect(both?.definition.priority == .importantAndUrgent)
        try await tap("core.task.priority.urgent", host: host)
        let important = try f.store.readTask(item.occurrence.reference)
        #expect(important?.definition.priority == .important)
        #expect(important?.occurrence == item.occurrence && important?.document == item.document)
        try #require(f.session.invoke(.draftDiscard, input: .init(target: item.occurrence.reference)))
        try await SystemPageHost.settle(host.window)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("core.task.priority.badge"))
    }

    private func submit(_ source: String, host: CoreTaskNativeHost) async throws {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let placeholder = L10n.string("core.tasks.search", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
    }

    private func tap(_ key: String, host: CoreTaskNativeHost) async throws {
        let button = try SettingsButtonTestSupport.button(key, locale: host.locale.identifier, in: host.window)
        try await SettingsButtonTestSupport.reveal(button, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
    }
}

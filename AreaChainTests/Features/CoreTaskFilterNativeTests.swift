import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskFilterNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func realFilterCommandClearAndExecutionReturnUseTheSameList(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        try CoreTodayFixtureClock().attach(tasks.today)
        let timing = " --plan-start 2026-03-08T03:00:00Z --plan-end 2026-03-08T04:00:00Z --plan-zone UTC"
        try #require(fixture.command("/task create Included --priority p1" + timing))
        try #require(fixture.command("/task create Excluded --priority p4" + timing))
        try #require(fixture.command("/today show"))
        await tasks.today.work?.value
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let request = language == "en" ? "/task filter --priority p1" : "/事项 筛选 --priority p1"
        try await submit(request, host: host)
        await tasks.today.work?.value
        try await SystemPageHost.settle(host.window)
        let filtered = try host.strings()
        #expect(filtered.contains("Included") && !filtered.contains("Excluded"))
        let selected = try #require(tasks.today.rows.first)
        try #require(host.window.makeFirstResponder(nil))
        try await key(125, "\u{f701}", host: host)
        try await key(36, "\r", host: host)
        #expect(workspace.currentTodayReturn?.occurrence == selected.reference && workspace.currentTodayReturn?.filter.priority == .p1)
        try await click("core.today.back", host: host)
        await tasks.today.work?.value
        try #require(host.window.makeFirstResponder(nil))
        try await key(49, " ", host: host)
        await tasks.today.work?.value
        #expect(try fixture.task.store.readTask(selected.reference)?.occurrence.state == .completed)
        try await SystemPageHost.settle(host.window)
        try #require(tasks.taskFilters.value(for: .today).isActive)
        try await click("core.task.filter.clear", host: host)
        await tasks.today.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(try host.strings().contains("Excluded"))
        #expect(!tasks.taskFilters.value(for: .today).isActive)
    }

    private func click(_ id: String, host: CoreTaskNativeHost) async throws {
        let button = try SettingsButtonTestSupport.button(id, locale: host.locale.identifier, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(button, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
    }

    private func submit(_ text: String, host: CoreTaskNativeHost) async throws {
        let title = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == title })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await key(36, "\r", host: host)
    }

    private func key(_ code: UInt16, _ text: String, host: CoreTaskNativeHost) async throws {
        NSApp.postEvent(try PickerNativeTestSupport.key(code: code, chars: text, in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}

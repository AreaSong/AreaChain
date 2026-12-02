import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCalendarNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func calendarUsesTheRealWindowKeyboardAndOriginalTaskEditor(language: String) async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let plan = " --plan-start 2026-03-09T09:00:00Z --plan-end 2026-03-09T10:00:00Z --plan-zone UTC"
        try #require(f.command("/task create Review --priority p1" + plan))
        try #require(f.command("/task create Other --priority p2" + plan))
        let item = try f.workspace.tasks.readTarget(.name("Review"))
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        let command = language == "en" ? "/calendar day 2026-03-08 --zone UTC" : "/日历 选日 2026-03-08 --zone UTC"
        try await submit(command, through: host)
        let calendar = f.workspace.tasks.calendar
        await calendar.work?.value
        try await SystemPageHost.settle(host.window)
        let mode = language == "en" ? "/calendar mode week" : "/日历 视图 week"
        try await submit(mode, through: host)
        await calendar.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(calendar.context?.span == .week && calendar.context?.day.day == 8)
        let filter = language == "en" ? "/task filter --priority p1" : "/事项 筛选 --priority p1"
        try await submit(filter, through: host)
        await calendar.work?.value
        #expect(calendar.openCounts()["2026-03-09"] == 1 && calendar.range?.filter.priority == .p1)
        try await keepArrowWithCommandEditor(f.workspace, through: host)
        try #require(host.window.makeFirstResponder(nil))
        NSApp.postEvent(try PickerNativeTestSupport.key(code: 124, chars: "\u{f703}", in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
        await calendar.work?.value
        #expect(calendar.context?.day.day == 9)
        try await SystemPageHost.settle(host.window)
        NSApp.postEvent(try host.returnEvent(), atStart: false)
        try await SystemPageHost.settle(host.window)
        #expect(calendar.listFocused && calendar.occurrence == item.occurrence.reference)
        NSApp.postEvent(try host.returnEvent(), atStart: false)
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.navigation.selectedTab == .allItems && f.workspace.tasks.activeEditDraft?.baseline == item)
        let back = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.calendar.back"
        })
        try await SettingsButtonTestSupport.reveal(back, in: host.window)
        try await SettingsButtonTestSupport.click(back, in: host.window)
        await calendar.work?.value
        #expect(f.workspace.navigation.selectedTab == .calendar && calendar.occurrence == item.occurrence.reference)
        #expect(calendar.rows.map(\.definition.title) == ["Review"] && calendar.range?.filter.priority == .p1)
        #expect(try f.task.store.readTask(item.occurrence.reference) == item)
        let clear = try SettingsButtonTestSupport.button("core.task.filter.clear", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(clear, in: host.window)
        try await SettingsButtonTestSupport.click(clear, in: host.window)
        await calendar.work?.value
        #expect(calendar.openCounts()["2026-03-09"] == 2 && calendar.range?.filter.isActive == false)
    }

    private func submit(_ source: String, through host: CoreTaskNativeHost) async throws {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try commandField(host)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
    }

    private func keepArrowWithCommandEditor(_ workspace: CoreWorkspaceSession, through host: CoreTaskNativeHost) async throws {
        let field = try commandField(host), command = "/calendar today"
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(command, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        let before = workspace.tasks.calendar.context
        editor.setSelectedRange(.init(location: 2, length: 0))
        NSApp.postEvent(try PickerNativeTestSupport.key(code: 124, chars: "\u{f703}", in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
        #expect(editor.selectedRange() == .init(location: 3, length: 0))
        #expect(workspace.tasks.commandDraft == command && workspace.tasks.calendar.context == before)
        editor.insertText("", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
    }

    private func commandField(_ host: CoreTaskNativeHost) throws -> DaybookAppKitTextField {
        let placeholder = L10n.string("content.search.currentList", locale: host.locale)
        return try #require(host.fields.first { $0.placeholderString == placeholder }, "Localized calendar command field")
    }
}

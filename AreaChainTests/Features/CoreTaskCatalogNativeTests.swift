import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskCatalogNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func defaultReminderFiltersShowTheRangeHintAndDistinguishNoMatchesFromNoItems(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, catalog = workspace.tasks.taskCatalog
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        let english = language == "en"
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: english ? .light : .dark,
            size: english ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let empty = L10n.string("core.task.catalog.empty", locale: host.locale)
        let filtered = L10n.string("core.task.filter.empty", locale: host.locale)
        let range = L10n.string("core.task.recurrence.range", locale: host.locale)
        let hint = L10n.format("core.task.catalog.reminders.range %@", locale: host.locale, range)
        #expect(try host.strings().contains(empty))
        try #require(fixture.command("/task create Without"))
        try #require(fixture.command("/task create Loop" + catalogRepeatRule))
        await catalog.work(in: workspace)?.value
        try await submit(english ? "/task filter --reminders unset" : "/事项 筛选 --reminders unset", host: host)
        await catalog.work(in: workspace)?.value
        try await SystemPageHost.settle(host.window)
        #expect(catalog.items.map(\.definition.title) == ["Without"])
        #expect(try host.strings().contains(hint))
        #expect(try !host.strings().contains("Loop"))
        try await submit("/task filter --reminders set", host: host)
        await catalog.work(in: workspace)?.value
        try await SystemPageHost.settle(host.window)
        #expect(catalog.items.isEmpty && catalog.evidence?.filter.reminders == .set && catalog.next == nil)
        let shown = try host.strings()
        #expect(shown.contains(filtered) && shown.contains(hint) && !shown.contains(empty))
    }

    @Test(arguments: ["en", "zh-Hans"])
    func defaultPageOpensZeroExecutionThroughTheButtonAndCommand(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, catalog = tasks.taskCatalog
        try #require(fixture.command("/task create One-time"))
        try #require(fixture.command("/task create Loop" + catalogRepeatRule))
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        let loop = try #require(catalog.items.first { $0.definition.title == "Loop" })
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let strings = try host.strings()
        #expect(strings.contains("One-time") && strings.contains("Loop"))
        #expect(strings.contains(language == "en" ? "Recurring task" : "重复事项"))
        let label = L10n.format("core.task.catalog.open %@", locale: host.locale, loop.definition.title)
        try await click(label, language: language, host: host)
        let first = try #require(tasks.activeSharedDraft)
        #expect(first.object == loop.object && tasks.activeEditDraft == nil)
        #expect(workspace.currentTaskCatalogReturn?.object == loop.object)
        try await click("core.task.catalog.back", language: language, host: host)
        await catalog.work(in: workspace)?.value
        try await SystemPageHost.settle(host.window)
        #expect(tasks.activeSharedDraft == nil && catalog.items.contains(loop))

        try await submit(language == "en" ? "/task open-definition Loop" : "/事项 打开定义 Loop", host: host)
        #expect(tasks.activeSharedDraft === first && workspace.currentTaskCatalogReturn?.object == loop.object)
        #expect(tasks.activeEditDraft == nil && tasks.commandDraft.isEmpty)
        let range = try OccurrencePlanRange(dates: .init(
            start: CivilDate(year: 2026, month: 3, day: 8), endExclusive: CivilDate(year: 2026, month: 3, day: 10)),
            zone: .init("UTC"))
        let planned = try fixture.task.store.listTaskPlans(in: range, limit: 10)
        #expect(planned.items.count == 2)
        for item in planned.items { #expect(try fixture.task.store.readTask(item.reference) == nil) }
    }

    private func click(_ key: String, language: String, host: CoreTaskNativeHost) async throws {
        let control = try SettingsButtonTestSupport.button(key, locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(control, in: host.window)
        try await SettingsButtonTestSupport.click(control, in: host.window)
    }

    private func submit(_ value: String, host: CoreTaskNativeHost) async throws {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(value, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        NSApp.postEvent(try PickerNativeTestSupport.key(code: 36, chars: "\r", in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}

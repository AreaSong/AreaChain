import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreGanttNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeMonthNavigationUsesTheOriginalExecutionActions(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, lane = tasks.gantt
        let clock = try CoreTodayFixtureClock(); clock.attach(lane)
        let original = "/task create Overnight --priority p1 --plan-start 2026-03-31T22:30:00Z --plan-end 2026-04-01T02:00:00Z --plan-zone UTC"
            + " --deadline-at 2026-04-03T03:00:00Z"
        try #require(fixture.command(original))
        let afternoon = "/task create Afternoon --priority p2 --plan-start 2026-04-01T12:00:00Z"
            + " --plan-end 2026-04-01T13:00:00Z --plan-zone UTC"
        try #require(fixture.command(afternoon))
        try #require(fixture.command("/gantt month 2026-03-31 --zone UTC"))
        await lane.work?.value
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let initial = NativeSyntaxUI.identifiers(in: host.window)
        #expect(initial.contains("workspace.sidebar.tab.gantt") && initial.contains("core.gantt.page"))

        let next = language == "en" ? "/gantt next" : "/安排 下月"
        _ = try enter(next, host: host)
        try await key(36, "\r", host: host)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        let april = CorePlanDateLabel.text("2026-04-01", template: "yMMMM", locale: host.locale) + " · UTC"
        #expect(try host.strings().contains(april))
        #expect(try host.strings().contains("Afternoon"))
        let sort = language == "en" ? "/gantt sort priority" : "/安排 排序 priority"
        _ = try enter(sort, host: host)
        try await key(36, "\r", host: host)
        await lane.work?.value
        #expect(lane.range?.order == .priority && lane.rows.map(\.definition.title) == ["Overnight", "Afternoon"])
        let filter = language == "en" ? "/task filter --priority p1" : "/事项 筛选 --priority p1"
        _ = try enter(filter, host: host)
        try await key(36, "\r", host: host)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        let filtered = try host.strings()
        #expect(lane.range?.filter.priority == .p1 && !filtered.contains("Afternoon"))
        let row = try #require(lane.rows.first)
        #expect(lane.isComplete && lane.context?.day.month == 4)
        #expect(lane.ganttTimeline?.placements[row.reference]?.columns == [0..<1])
        let rendered = try host.strings()
        let occurrence = try #require(fixture.task.store.readTask(row.reference)?.occurrence)
        let deadline = try #require(occurrence.timing.deadline)
        #expect(rendered.contains(CoreTaskTimingDisplay.deadline(deadline, locale: host.locale)))
        #expect(rendered.contains(language == "en" ? "Occurrences" : "事项执行"))

        try #require(host.window.makeFirstResponder(nil))
        try await key(125, "\u{f701}", host: host)
        #expect(lane.occurrence == row.reference)
        try await preservesTextFocus(host, workspace: workspace, reference: row.reference)
        try #require(host.window.makeFirstResponder(nil))
        try await key(36, "\r", host: host)
        #expect(workspace.currentGanttReturn?.occurrence == row.reference && workspace.navigation.selectedTab == .allItems)
        #expect(workspace.currentGanttReturn?.filter.priority == .p1)
        #expect(workspace.currentGanttReturn?.order == .priority)
        try await click("core.gantt.back", host: host)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(lane.occurrence == row.reference && lane.context?.day.month == 4 && workspace.navigation.selectedTab == .gantt)
        try #require(host.window.makeFirstResponder(nil))
        try await key(49, " ", host: host)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(try fixture.task.store.readTask(row.reference)?.occurrence.state == .completed)
        #expect(lane.item(row.reference)?.planBrowseState == .completed)

        let clear = try SettingsButtonTestSupport.button("core.task.filter.clear", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(clear, in: host.window)
        try await SettingsButtonTestSupport.click(clear, in: host.window)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        let cleared = try host.strings()
        #expect(lane.range?.filter.isActive == false && cleared.contains("Afternoon"))
        try await chooseDefaultOrder(host)
        await lane.work?.value
        #expect(lane.range?.order == .stable)
        try await click("period.today", host: host)
        await lane.work?.value
        #expect(lane.context?.day.month == 3 && lane.context?.zone.identifier == "UTC")
    }

    private func chooseDefaultOrder(_ host: CoreTaskNativeHost) async throws {
        let window = host.window
        let menu = try SettingsButtonTestSupport.button("core.gantt.sort.priority", locale: host.locale.identifier, in: window, unique: true)
        try await SettingsButtonTestSupport.reveal(menu, in: window)
        try await SettingsButtonTestSupport.click(menu, in: window)
        let label = L10n.string("core.gantt.sort.stable", locale: host.locale)
        let option = try #require(([window] + (window.childWindows ?? [])).compactMap { owner in
            SettingsButtonTestSupport.buttons(in: owner).first {
                SettingsButtonTestSupport.value($0, "accessibilityLabel") as? String == label ||
                    SettingsButtonTestSupport.value($0, "accessibilityTitle") as? String == label
            }.map { (node: $0, window: owner) }
        }.first, "Expected the default-order option in this arrangement popover")
        if option.window.isKeyWindow { try await SettingsButtonTestSupport.click(option.node, in: option.window) }
        else {
            let press = NSSelectorFromString("accessibilityPerformPress")
            try #require(option.node.responds(to: press))
            _ = option.node.perform(press)
            try await SystemPageHost.settle(window)
        }
    }

    private func preservesTextFocus(_ host: CoreTaskNativeHost, workspace: CoreWorkspaceSession, reference: OccurrenceRef) async throws {
        let command = "/gantt refresh"
        let editor = try enter(command, host: host)
        try await key(49, " ", host: host)
        #expect(workspace.tasks.commandDraft == command + " " && workspace.tasks.gantt.occurrence == reference)
        #expect(workspace.tasks.gantt.item(reference)?.planBrowseState == .pending)
        editor.insertText("", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
    }

    private func click(_ identifier: String, host: CoreTaskNativeHost) async throws {
        let control = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        }, "Expected native action \(identifier). Visible identifiers: \(NativeSyntaxUI.identifiers(in: host.window))")
        try await SettingsButtonTestSupport.reveal(control, in: host.window)
        try await SettingsButtonTestSupport.click(control, in: host.window)
    }

    private func enter(_ text: String, host: CoreTaskNativeHost) throws -> NSTextView {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        return editor
    }

    private func key(_ code: UInt16, _ characters: String, host: CoreTaskNativeHost) async throws {
        NSApp.postEvent(try PickerNativeTestSupport.key(code: code, chars: characters, in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}

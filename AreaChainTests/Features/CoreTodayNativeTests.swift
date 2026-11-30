import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTodayNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func windowCompletesReopensAndReturnsFromTheExactTodayExecution(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, lane = workspace.tasks.today
        let clock = try CoreTodayFixtureClock(); clock.attach(lane)
        let repeats = try await seedToday(fixture)
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let displayed = try host.strings()
        let expectedDate = CorePlanDateLabel.text("2026-03-08", template: "yMMMdEEE", locale: host.locale)
            + " · " + clock.zone.identifier
        #expect(displayed.contains(expectedDate), "Current civil date and zone must appear in the native window: \(displayed)")
        let expectedCounts = language == "en" ? "Scheduled today: 3 open, 0 completed, 0 skipped, 0 cancelled"
            : "今日安排：未关闭 3 项，已完成 0 项，已跳过 0 项，已取消 0 项"
        #expect(displayed.contains(expectedCounts))
        for row in repeats {
            let initial = try fixture.task.store.readTask(row.reference)
            #expect(initial == nil)
        }

        try #require(host.window.makeFirstResponder(nil))
        try await key(125, "\u{f701}", host: host)
        try await key(125, "\u{f701}", host: host)
        let target = try #require(lane.occurrence)
        let other = try #require(repeats.first { $0.reference != target })
        try #require(repeats.contains { $0.reference == target })
        try await keepsSpaceWithTheActualTextEditor(host, workspace: workspace, selected: target)
        let beforeWrite = try fixture.task.store.readTask(target)
        #expect(beforeWrite == nil)

        try #require(host.window.makeFirstResponder(nil))
        try await key(49, " ", host: host)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        let completed = try fixture.task.store.readTask(target)
        #expect(completed?.occurrence.state == .completed && lane.occurrence == target)
        let reopen = try node("core.task.recurrence.reopen", host: host)
        try await SettingsButtonTestSupport.reveal(reopen, in: host.window)
        try await SettingsButtonTestSupport.click(reopen, in: host.window)
        await lane.work?.value
        let reopened = try fixture.task.store.readTask(target)
        #expect(reopened?.occurrence.state == .pending && reopened?.occurrence.reference == target)
        try #require(host.window.makeFirstResponder(nil))
        try await key(36, "\r", host: host)
        #expect(workspace.currentTodayReturn?.occurrence == target && workspace.navigation.selectedTab == .allItems)
        let back = try node("core.today.back", host: host)
        try await SettingsButtonTestSupport.reveal(back, in: host.window)
        try await SettingsButtonTestSupport.click(back, in: host.window)
        await lane.work?.value
        #expect(workspace.navigation.selectedTab == .today && lane.occurrence == target)
        let distinct = try fixture.task.store.readTask(other.reference)
        #expect(distinct == nil)

        clock.now = try todayFixtureDate("2026-03-09T00:00:00Z")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(lane.context?.day.day == 9 && lane.occurrence == nil)
        #expect(!lane.dayRows().scheduled.contains { $0.definition.title == "Once" })
    }

    private func keepsSpaceWithTheActualTextEditor(_ host: CoreTaskNativeHost, workspace: CoreWorkspaceSession,
                                                   selected: OccurrenceRef) async throws {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        let command = "/today refresh"
        editor.insertText(command, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        editor.setSelectedRange(.init(location: 2, length: 0))
        try await key(124, "\u{f703}", host: host)
        #expect(editor.selectedRange().location == 3)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        try await key(49, " ", host: host)
        #expect(workspace.tasks.commandDraft == command + " " && workspace.tasks.today.occurrence == selected)
        editor.insertText("", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
    }

    private func node(_ identifier: String, host: CoreTaskNativeHost) throws -> NSObject {
        try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        }, "Native Today element \(identifier)")
    }

    private func key(_ code: UInt16, _ characters: String, host: CoreTaskNativeHost) async throws {
        NSApp.postEvent(try PickerNativeTestSupport.key(code: code, chars: characters, in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}

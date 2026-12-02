import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskAttentionNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func windowOpensCompletesAndReschedulesOneExecution(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, attention = tasks.attention
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        try seedAttention(fixture)
        try #require(fixture.command("/pending show")); await attention.work?.value
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        try await submit(language == "en" ? "/pending filters upcoming --days 7" : "/待处理 范围 upcoming --days 7",
            through: host)
        await attention.work?.value
        try await SystemPageHost.settle(host.window)
        let upcoming = try #require(attention.rows.first)
        #expect(attention.complete && attention.rows.count == 1 && upcoming.match.plan && upcoming.match.deadline)
        let rendered = try host.strings()
        #expect(rendered.contains(language == "en" ? "Upcoming plan" : "即将开始的计划"))
        #expect(rendered.contains(language == "en" ? "Upcoming deadline" : "即将到期的截止"))

        try await submit(language == "en" ? "/pending filters plan-passed" : "/待处理 范围 plan-passed", through: host)
        await attention.work?.value
        try await SystemPageHost.settle(host.window)
        let first = try #require(attention.rows.first)
        let repeats = attention.rows.filter { $0.item.definition.kind == .repeating }
        try #require(repeats.count == 2 && first.item.definition.kind == .repeating)
        for row in repeats {
            let stored = try fixture.task.store.readTask(row.item.reference)
            #expect(stored == nil)
        }
        try #require(host.window.makeFirstResponder(nil))
        try await key(125, "\u{f701}", through: host)
        #expect(attention.occurrence == first.item.reference)
        try await key(36, "\r", through: host)
        #expect(workspace.currentAttentionReturn?.occurrence == first.item.reference && workspace.navigation.selectedTab == .allItems)
        let nodes = SettingsButtonTestSupport.elements(host.window.contentView)
        let back = try #require(nodes.first { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.pending.back" })
        try await SettingsButtonTestSupport.reveal(back, in: host.window)
        try await SettingsButtonTestSupport.click(back, in: host.window)
        await attention.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(workspace.navigation.selectedTab == .pending && attention.occurrence == first.item.reference)
        let opened = try fixture.task.store.readTask(first.item.reference)
        #expect(opened == nil)

        try #require(host.window.makeFirstResponder(nil))
        try await key(49, " ", through: host)
        await attention.work?.value
        let completed = try fixture.task.store.readTask(first.item.reference)
        #expect(completed?.occurrence.state == .completed && attention.item(first.item.reference) == nil)
        let once = try #require(attention.rows.first { $0.item.definition.title == "Old" })
        let ref = once.item.reference
        let target = "occ:\(ref.task.library.rawValue)/\(ref.task.object.rawValue)/\(ref.occurrence.rawValue)"
        let schedule = "/task schedule \(target) --plan-start 2026-03-09T03:00:00Z --plan-end 2026-03-09T04:00:00Z --plan-zone UTC"
        try await submit(schedule, through: host)
        await attention.work?.value
        let moved = try fixture.task.store.readTask(ref)
        guard case .interval(let interval) = moved?.occurrence.timing.plan else { Issue.record("Expected the explicit new interval"); return }
        let expectedStart = try todayFixtureDate("2026-03-09T03:00:00Z")
        #expect(interval.start.value == expectedStart && attention.item(ref) == nil)
        let untouched = try #require(repeats.last)
        let stillDerived = try fixture.task.store.readTask(untouched.item.reference)
        #expect(stillDerived == nil)
    }

    private func submit(_ text: String, through host: CoreTaskNativeHost) async throws {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await key(36, "\r", through: host)
    }

    private func key(_ code: UInt16, _ characters: String, through host: CoreTaskNativeHost) async throws {
        NSApp.postEvent(try PickerNativeTestSupport.key(code: code, chars: characters, in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}

import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTodayPreviewNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func twoSectionsUseRealCommandsKeyboardAndTheirOriginalReturn(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, preview = tasks.todayPreviews
        try CoreTodayFixtureClock().attach(tasks.today)
        try seedTodayPreviews(fixture)
        try #require(fixture.command("/today show"))
        await tasks.today.work?.value
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        #expect(preview.expanded.isEmpty)
        #expect(try host.strings().contains(language == "en" ? "Unfinished Yesterday" : "昨天未完成"))
        try await clickYesterdayChip(language: language, host: host)
        await preview.yesterday.work?.value
        let yesterday = try #require(preview.rows(in: .yesterday).first { $0.definition.title == "Overnight" })
        let showUpcoming = language == "en" ? "/today upcoming show" : "/今日 即将 展开"
        _ = try enter(showUpcoming, host: host)
        try await key(36, "\r", host: host)
        await preview.upcoming.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(preview.expanded == [.yesterday, .upcoming])
        #expect(preview.upcoming.rows.contains { $0.item.reference == yesterday.reference && $0.match.deadline })
        #expect(tasks.today.item(yesterday.reference) == yesterday)

        try #require(host.window.makeFirstResponder(nil))
        for _ in 0...preview.rows(in: .yesterday).count { try await key(125, "\u{f701}", host: host) }
        #expect(preview.focused == .upcoming && preview.upcoming.occurrence == yesterday.reference)
        let draft = "/today upcoming refresh"
        let editor = try enter(draft, host: host)
        try await key(49, " ", host: host)
        #expect(tasks.commandDraft == draft + " " && preview.upcoming.occurrence == yesterday.reference)
        editor.insertText("", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        try #require(host.window.makeFirstResponder(nil))
        try await key(36, "\r", host: host)
        #expect(workspace.todayPreviewReturnID(.upcoming) != nil && workspace.todayPreviewReturnID(.yesterday) == nil)
        try await click("core.today.upcoming.back", host: host)
        await preview.upcoming.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(workspace.navigation.selectedTab == .today && preview.focused == .upcoming)
        #expect(preview.upcoming.occurrence == yesterday.reference)
        try #require(host.window.makeFirstResponder(nil))
        try await key(49, " ", host: host)
        await tasks.today.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(try fixture.task.store.readTask(yesterday.reference)?.occurrence.state == .completed)
        #expect(tasks.today.item(yesterday.reference)?.planBrowseState == .completed)
        #expect(preview.yesterday.item(yesterday.reference) == nil && preview.upcoming.item(yesterday.reference) == nil)
        try await clickYesterdayChip(language: language, host: host)
        #expect(preview.expanded == [.upcoming] && preview.upcoming.complete)
    }

    private func clickYesterdayChip(language: String, host: CoreTaskNativeHost) async throws {
        try #require(NativeSyntaxUI.identifiers(in: host.window).contains("core.today.page"))
        let label = L10n.string("core.today.yesterday", locale: Locale(identifier: language))
        let matches = SettingsButtonTestSupport.buttons(in: host.window).filter {
            SettingsButtonTestSupport.value($0, "accessibilityLabel") as? String == label ||
                SettingsButtonTestSupport.value($0, "accessibilityTitle") as? String == label
        }
        let button = try #require(matches.count == 1 ? matches.first : nil, "Expected one yesterday chip in the mounted Today window")
        try await SettingsButtonTestSupport.click(button, in: host.window)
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

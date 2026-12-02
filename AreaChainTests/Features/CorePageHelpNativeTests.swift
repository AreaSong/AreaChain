import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CorePageHelpNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func sharedPopoverOpensFromButtonAndCommandAndClosesWithoutLosingInput(language: String) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, navigation = workspace.navigation
        try #require(fixture.command("/task create Retained"))
        try #require(fixture.command("/task open Retained"))
        let draft = try #require(workspace.tasks.activeSharedDraft)
        draft.title = "Unsaved draft"
        navigation.selectedTab = .gantt
        let english = language == "en"
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: english ? .light : .dark,
            size: english ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let source = try #require(workspace.pageHelpSource)
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        let button = try SettingsButtonTestSupport.button("workspace.page.info", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.click(button, in: host.window)
        #expect(navigation.pageHelp.presentation(for: source) != nil)
        try await key(53, "\u{1b}", host: host)
        #expect(navigation.pageHelp.presentation(for: source) == nil)

        let open = english ? "/help page" : "/帮助 页面"
        let editor = try enter(open, field: field, host: host)
        #expect(navigation.pageHelp.presentation(for: source) == nil)
        try await key(36, "\r", host: host)
        #expect(navigation.pageHelp.presentation(for: source) != nil && workspace.tasks.commandDraft.isEmpty)
        #expect(field.currentEditor() === editor && host.window.firstResponder === editor)

        _ = try enter(english ? "/help page close" : "/帮助 页面 关闭", field: field, host: host)
        #expect(navigation.pageHelp.presentation(for: source) != nil)
        try await key(36, "\r", host: host)
        #expect(navigation.pageHelp.presentation(for: source) == nil && workspace.tasks.commandDraft.isEmpty)

        let later = "/record create Later"
        _ = try enter(later, field: field, host: host)
        let info = try SettingsButtonTestSupport.button("workspace.page.info", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.click(info, in: host.window)
        #expect(navigation.pageHelp.presentation(for: source) != nil && workspace.tasks.commandDraft == later)
        let bounds = try #require(host.window.contentView).bounds
        try await SurfaceEventTestSupport.click(NSPoint(x: bounds.midX, y: bounds.minY + 6), in: host.window, delivery: "queue")
        #expect(navigation.selectedTab == .gantt && navigation.pageHelp.presentation(for: source) == nil)
        #expect(workspace.tasks.commandDraft == later)

        let help = try SettingsButtonTestSupport.button("workspace.page.info", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.click(help, in: host.window)
        let day = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "workspace.sidebar.tab.today"
        })
        try await SettingsButtonTestSupport.click(day, in: host.window)
        #expect(navigation.selectedTab == .today && workspace.pageHelpSource == nil)
        #expect(navigation.pageHelp.presentation(for: source) == nil && workspace.tasks.commandDraft == later)
        #expect(draft.title == "Unsaved draft" && draft.isDirty)
    }

    private func enter(_ text: String, field: DaybookAppKitTextField, host: CoreTaskNativeHost) throws -> NSTextView {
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

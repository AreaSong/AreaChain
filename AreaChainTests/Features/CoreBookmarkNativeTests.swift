import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreBookmarkNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeFieldsAndReturnSaveAndButtonsUseTheSameLifecycleAsCommands(language: String) async throws {
        let disk = try OrdinaryLibraryWorkspaceFixture(), session = disk.makeSession(withSource: false)
        let submit = OrdinaryLibraryWorkspaceFixture.submit
        #expect(!submit("/library create", session))
        await session.work?.value
        let workspace = try #require(session.workspace), bookmarks = try #require(workspace.bookmarks)
        try #require(submit(language == "en" ? "/bookmark list" : "/收藏 列表", session))
        let minimum = language == "zh-Hans", locale = Locale(identifier: language)
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.BookmarkNative." + UUID().uuidString)))
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: minimum ? .dark : .light, locale: language,
            size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let address = "https://example.test/%2f?x=1#Keep"
        try await type(address, placeholder: L10n.string("bookmarks.url", locale: locale), window: window)
        let notes = minimum ? "第一行\n第二行" : "First line\nSecond line"
        try await typeNotes(notes, label: L10n.string("bookmarks.notes", locale: locale), window: window)
        let title = minimum ? "测试收藏" : "Native bookmark"
        try await type(title, placeholder: L10n.string("bookmarks.manualTitle", locale: locale), window: window)
        try await SettingsButtonTestSupport.key(36, in: window)
        try await SystemPageHost.settle(window)
        let saved = try #require(bookmarks.items.first)
        #expect(saved.url == address && saved.title == title && saved.notes == notes && bookmarks.creator.text.url.isEmpty)
        try OverlaySurfaceTestSupport.record(window, name: "bookmark-active-" + language)
        try await click("bookmark.recycle", window: window)
        try await click("bookmarks.recycled", window: window)
        #expect(bookmarks.items.first?.isRecycled == true && bookmarks.items.first?.reference.object == saved.reference.object)
        try await click("bookmark.restore", window: window)
        try #require(submit(language == "en" ? "/bookmark list" : "/收藏 列表", session))
        #expect(bookmarks.items.first?.reference.object == saved.reference.object)
        #expect(bookmarks.items.first?.isRecycled == false && bookmarks.items.first?.reference != saved.reference)
        try #require(submit("/library close", session))
    }

    private func type(_ text: String, placeholder: String, window: NSWindow) async throws {
        let field = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }
            .first { $0.placeholderString == placeholder })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(window)
    }

    private func typeNotes(_ text: String, label: String, window: NSWindow) async throws {
        let editor = try #require(OverlaySurfaceTestSupport.descendants(window.contentView).compactMap { $0 as? DaybookAppKitTextView }
            .first { !$0.isFieldEditor && $0.isEditable })
        #expect(editor.accessibilityLabel() == label)
        try #require(window.makeFirstResponder(editor))
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(window)
    }

    private func click(_ id: String, window: NSWindow) async throws {
        let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        })
        try await SettingsButtonTestSupport.reveal(node, in: window)
        try await SettingsButtonTestSupport.click(node, in: window)
        try await SystemPageHost.settle(window)
    }
}

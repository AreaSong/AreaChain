import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryLibraryWorkspaceNativeTests {
    @Test(.tags(.backgroundWindow)) func chineseDarkMinimumWorkspaceShowsLocalControlsAndSharedPages() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), session = f.makeSession()
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OrdinaryWorkspace." + UUID().uuidString)))
        let size = DaybookMetrics.Window.workspaceMinSize
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: .dark, locale: "zh-Hans", size: size, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await SystemPageHost.settle(window)
        let root = try #require(window.contentView)
        let input = SettingsButtonTestSupport.elements(root).compactMap { $0 as? DaybookAppKitTextField }
        #expect(input.contains { $0.placeholderString == "输入资料库命令" })
        #expect(root.bounds.width <= size.width + 1 && root.bounds.height <= size.height + 1)
        #expect(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/资料库 创建", in: session))
        await session.work?.value
        let workspace = try #require(session.workspace)
        workspace.navigation.selectedTab = .diary
        try await SystemPageHost.settle(window)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("records.feedback"))
        #expect(window.contentView === root)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/资料库 关闭", in: session))
    }

    @Test func createButtonAndCloseCommandChangeTheSameWindowRoot() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), session = f.makeSession(withSource: false)
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OrdinaryWorkspace." + UUID().uuidString)))
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: .light, locale: "en", size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let nativeRoot = try #require(window.contentView)
        let initial = NativeSyntaxUI.identifiers(in: window)
        #expect(initial.contains("workspace.header.action.library.open"))
        #expect(initial.contains("library.feedback") && !initial.contains("core.tasks.feedback"))
        let create = try #require(SettingsButtonTestSupport.elements(nativeRoot).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "workspace.header.action.library.create"
        })
        try await SettingsButtonTestSupport.click(create, in: window)
        await session.work?.value
        try await SystemPageHost.settle(window)
        let opened = try #require(session.workspace)
        let openedIDs = NativeSyntaxUI.identifiers(in: window)
        #expect(window.contentView === nativeRoot)
        #expect(openedIDs.contains("core.tasks.feedback") && openedIDs.contains("workspace.header.action.library.close"))
        #expect(!openedIDs.contains("workspace.header.action.library.create"))
        opened.navigation.selectedTab = .attachments
        try await SystemPageHost.settle(window)
        let resources = NativeSyntaxUI.identifiers(in: window)
        #expect(resources.contains("resources.page") && !resources.contains("workspace.header.action.resource.draft-new"))
        #expect(!resources.contains("resources.name") && !resources.contains("resources.save"))
        opened.navigation.selectedTab = .diary
        opened.tasks.createTitle = "Keep this draft"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        try await SystemPageHost.settle(window)
        #expect(session.workspace === opened && session.messageKey == "core.tasks.unsaved")
        #expect(NativeSyntaxUI.identifiers(in: window).contains("library.feedback"))
        opened.tasks.createTitle = ""
        opened.navigation.selectedTab = .allItems
        try await SystemPageHost.settle(window)
        let input = try #require(SettingsButtonTestSupport.elements(nativeRoot).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: Locale(identifier: "en"))
        })
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("/library close", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
        #expect(session.workspace == nil && session.commandBuffer.text.isEmpty)
        #expect(window.contentView === nativeRoot)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("workspace.header.action.library.open"))
        #expect(!NativeSyntaxUI.identifiers(in: window).contains("core.tasks.feedback"))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: session))
        await session.work?.value
        try await SystemPageHost.settle(window)
        #expect(session.workspace?.library == opened.library)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("workspace.header.action.library.close"))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
    }
}

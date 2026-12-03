import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceMenuTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeMenuReopensOneHostAndUsesTheCurrentSearchAndSettingsRoutes(language: String) async throws {
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: language)
        defer { fixture.close() }
        let session = fixture.host.session
        let menu = try verifyMenuTitles(fixture)

        try menu.choose(.workspace)
        let first = try #require(fixture.host.window.hostedWindow)
        if language == "zh-Hans" { first.setContentSize(fixture.host.window.minimumContentSize) }
        try await NativeSyntaxUI.prepareFocus(in: first)
        try await SystemPageHost.settle(first)
        first.performClose(nil)
        try #require(!first.isVisible && !fixture.host.window.isOpen)
        try menu.choose(.search)
        let reopened = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: reopened)
        try await SystemPageHost.settle(reopened)
        let field = try fixture.field(in: reopened, key: "library.command")
        _ = try fixture.editor(field, in: reopened)
        #expect(session.workspace == nil && session.work == nil)
        #expect(try fixture.libraryContents() == fixture.originalContents)

        try menu.choose(.settings)
        try await SystemPageHost.settle(reopened)
        #expect(session.navigation.selectedTab == .settings)
        #expect(!NativeSyntaxUI.identifiers(in: reopened).contains("syntax.shortcut.record.search"))
        try await fixture.enter("/去页面 快捷键", field: field, in: reopened)
        #expect(session.navigation.selectedTab == .shortcuts)
        try requireShortcutsRecorder(in: reopened)
        #expect(session.workspace == nil && session.work == nil)
        try await fixture.enter("/library create", field: field, in: reopened)
        await session.work?.value
        try await SystemPageHost.settle(reopened)
        let workspace = try #require(session.workspace)
        try await verifyMountedRoutes(workspace, fixture: fixture, menu: menu, window: reopened)
    }

    @Test func statusSceneEligibilityAndUnattachedMenuDoNotCreateAHost() {
        #expect(AppLaunchPolicy.application.showsOrdinaryStatusMenu)
        #expect(!AppLaunchPolicy.testing.showsOrdinaryStatusMenu)
        #expect(!AppLaunchPolicy.interactiveQA.showsOrdinaryStatusMenu)
        #expect(!AppLaunchPolicy.rejected(.buildIdentity).showsOrdinaryStatusMenu)
        let delegate = AppDelegate()
        #expect(!OrdinaryWorkspaceMenuItem.workspace.isEnabled(in: delegate))
        #expect(!OrdinaryWorkspaceMenuItem.search.isEnabled(in: delegate))
        #expect(!OrdinaryWorkspaceMenuItem.settings.isEnabled(in: delegate))
        #expect(OrdinaryWorkspaceMenuItem.quit.isEnabled(in: delegate))
    }

    private func verifyMenuTitles(_ fixture: CoreSearchFocusNativeTests.FocusFixture) throws -> NSMenu {
        let delegate = fixture.delegate, locale = fixture.preferences.resolvedLocale
        let shortcut = try #require(fixture.preferences.ordinarySearchShortcut)
        let title = L10n.string("shortcut.search", locale: locale)
        let defaultName = ShortcutAction.search.defaultChord.displayName(locale: locale)
        #expect(OrdinaryWorkspaceMenuItem.search.title(in: delegate) == "\(title) (\(defaultName))")
        let custom = ShortcutChord(keyCode: 0x28, modifiers: ShortcutModifier.command | ShortcutModifier.shift)
        try #require(shortcut.apply(.custom(custom), from: shortcut.capture()) == .saved)
        let customName = custom.displayName(locale: locale)
        #expect(OrdinaryWorkspaceMenuItem.search.title(in: delegate) == "\(title) (\(customName))")
        try #require(shortcut.apply(.disabled, from: shortcut.capture()) == .saved)
        let menu = NSMenu(ordinaryWorkspace: delegate)
        #expect(menu.items.map(\.title) == [
            L10n.string("window.workspace", locale: locale), title, L10n.string("window.settings", locale: locale), "",
            L10n.string("footer.quit", locale: locale)
        ])
        #expect(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.isEnabled && $0.keyEquivalent.isEmpty })
        return menu
    }

    private func verifyMountedRoutes(_ workspace: CoreWorkspaceSession, fixture: CoreSearchFocusNativeTests.FocusFixture,
                                     menu: NSMenu, window: NSWindow) async throws {
        let draft = workspace.records.creator
        draft.title = "Unsubmitted original"
        let search = try #require(workspace.search)
        workspace.restoreSearchInput("retained search")
        await search.search("retained search", localeIdentifier: "en", immediately: true)?.value
        try #require(search.isPresented)
        try await SystemPageHost.settle(window)
        window.performClose(nil)
        try #require(!window.isVisible)
        try menu.choose(.workspace)
        let reopened = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: reopened)
        try await SystemPageHost.settle(reopened)
        #expect(fixture.host.session.workspace === workspace && workspace.records.creator === draft)
        #expect(search.isPresented && workspace.tasks.commandDraft == "retained search")
        try menu.choose(.settings)
        try await SystemPageHost.settle(reopened)
        #expect(workspace.navigation.selectedTab == .settings && !search.isPresented)
        #expect(!NativeSyntaxUI.identifiers(in: reopened).contains("syntax.shortcut.record.search"))
        #expect(draft.title == "Unsubmitted original" && workspace.tasks.commandDraft == "retained search")
    }

    private func requireShortcutsRecorder(in window: NSWindow) throws {
        let frame = try NativeSyntaxUI.frame("syntax.shortcut.record.search", in: window)
        let contents = try #require(window.contentView)
        try #require(contents.convert(contents.bounds, to: nil).intersects(frame))
    }
}

@MainActor
extension NSMenu {
    convenience init(ordinaryWorkspace delegate: AppDelegate) {
        self.init()
        autoenablesItems = false
        for item in OrdinaryWorkspaceMenuItem.allCases {
            if item == .quit { addItem(.separator()) }
            let entry = NSMenuItem(title: item.title(in: delegate), action: item.selector, keyEquivalent: "")
            entry.target = delegate
            entry.isEnabled = item.isEnabled(in: delegate)
            addItem(entry)
        }
    }

    func choose(_ item: OrdinaryWorkspaceMenuItem) throws {
        let index = try #require(items.firstIndex { $0.action == item.selector && $0.isEnabled })
        performActionForItem(at: index)
    }
}

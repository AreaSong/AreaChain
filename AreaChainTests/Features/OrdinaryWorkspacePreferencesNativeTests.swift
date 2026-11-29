import AppKit
import ApplicationCore
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspacePreferencesNativeTests {
    @Test func ownedAppearanceAndBothHistoriesSurviveTheSameWindowAndLibraryReopen() async throws {
        let fixture = try OrdinaryWorkspacePreferenceFixture()
        defer { fixture.close() }
        let session = fixture.host.session
        let window = try fixture.show()
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await fixture.expectAppearance(.light)
        try await fixture.enter("/theme dark")
        try await fixture.enter("/lang zh")
        #expect(fixture.preferences.language == .chinese && session.workspace == nil)
        try await fixture.expectAppearance(.dark)
        try await fixture.enter("/撤销")
        #expect(session.messageKey == "core.history.unavailable" && session.commandBuffer.text == "/撤销")
        let history = session.registry.historyStore
        try await fixture.enter("/历史 --scope app")
        #expect(session.commandBuffer.text.isEmpty && history.appliedEntries.count == 2)

        try await fixture.enter("/library create")
        await session.work?.value
        let first = try #require(session.workspace)
        let collections = try #require(first.collections)
        try await fixture.enter("/collection create --title Before")
        await collections.work?.value
        try await fixture.enter("/collection rename Before --title After")
        await collections.work?.value
        let renamed = try await collections.readCurrent(.name("After"))
        try await fixture.enter("/撤销 --scope app")
        #expect(fixture.preferences.language == .english && history.undoneEntries.count == 1)
        let unchanged = try await collections.readCurrent(.reference(renamed.reference.object))
        #expect(unchanged == renamed)
        try await fixture.enter("/redo --scope app")
        #expect(fixture.preferences.language == .chinese && history.appliedEntries.count == 2)

        try await fixture.enter("/library close")
        #expect(session.workspace == nil && session.registry.historyStore === history)
        try await fixture.enter("/撤销 --scope app")
        #expect(fixture.preferences.language == .english)
        try await fixture.enter("/library open")
        await session.work?.value
        let reopened = try #require(session.workspace)
        #expect(reopened !== first && reopened.library == first.library && reopened.registry.historyStore === history)
        try await fixture.enter("/undo")
        await reopened.businessHistory?.work?.value
        let currentCollections = try #require(reopened.collections)
        let restored = try await currentCollections.readCurrent(.reference(renamed.reference.object))
        #expect(restored.title == "Before" && fixture.preferences.language == .english && history.undoneEntries.count == 1)
        try await fixture.enter("/redo --scope app")
        #expect(fixture.preferences.language == .chinese && history.appliedEntries.count == 2)
        let reread = AppPreferences(defaults: fixture.defaults)
        #expect(reread.language == .chinese && reread.appearance == .dark && fixture.host.window.hostedWindow === window)
        try await fixture.enter("/主题 浅色")
        try await fixture.expectAppearance(.light)
        try await fixture.enter("/语言 英文")
        #expect(fixture.preferences.language == .english && session.commandBuffer.text.isEmpty && history.appliedEntries.count == 4)
    }

    @Test func sharedPickersStayOutOfHistoryAndOldMountsCannotWriteOrUndo() async throws {
        let fixture = try OrdinaryWorkspacePreferenceFixture()
        defer { fixture.close() }
        let session = fixture.host.session
        let window = try fixture.show()
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await fixture.enter("/theme dark")
        let history = session.registry.historyStore
        try await fixture.openSettings()
        let previousChoice = try #require(session.mountedPreferenceChoice())
        try await fixture.openSettingsAfterLeaving()
        #expect(previousChoice(.appearance(.system), .theme) != nil && fixture.preferences.appearance == .dark)
        try await fixture.pick("settings.look", label: "appearance.system")
        try await fixture.expectAppearance(.system)
        try await fixture.pick("settings.language", label: "language.chinese")
        #expect(fixture.preferences.language == .chinese && history.appliedEntries.count == 1)
        try await fixture.enter("/撤销 --scope app")
        #expect(session.commandBuffer.text == "/撤销 --scope app" && history.appliedEntries.count == 1)
        #expect(session.messageArguments == [L10n.string("pref.feedback.historyChanged", locale: fixture.preferences.resolvedLocale)])

        try await fixture.enter("/主题 浅色")
        try await fixture.expectAppearance(.light)
        try await fixture.enter("/library create")
        await session.work?.value
        try await fixture.openSettings()
        try await fixture.pick("settings.language", label: "language.english")
        let priorMount = try PreferenceMountTicket(session)
        let oldMenu = try fixture.freezeOption("appearance.dark")
        try await fixture.enter("/window close @current")
        try #require(!window.isVisible)
        fixture.host.show()
        try await NativeSyntaxUI.prepareFocus(in: window)
        try priorMount.checkStale(session, prefs: fixture.preferences)
        try await fixture.requireStaleOption(oldMenu, label: "appearance.dark", expected: .light)
        try await fixture.expectAppearance(.light)
        try await fixture.enter("/undo --scope app")
        try await fixture.expectAppearance(.system)
        try await fixture.openSettings()
        let priorLibrary = try PreferenceMountTicket(session)
        try await fixture.enter("/library close")
        try #require(session.workspace == nil)
        try priorLibrary.checkStale(session, prefs: fixture.preferences)
        try await fixture.enter("/redo --scope app")
        try await fixture.expectAppearance(.light)
        let applied = history.appliedEntries
        try await fixture.openSettings()
        try await fixture.pick("settings.look", label: "appearance.dark")
        try await fixture.expectAppearance(.dark)
        #expect(history.appliedEntries == applied)
    }
}

@MainActor private final class OrdinaryWorkspacePreferenceFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let defaults: UserDefaults
    let suite: String
    let preferences: AppPreferences
    let delegate = AppDelegate()
    let registry = WindowRegistry(activationPolicyHandler: { _ in })
    let host: OrdinaryLibraryWorkspaceHost
    let outside = NSWindow()
    let processAppearance = NSApp.appearance
    let activation = NSApp.activationPolicy()
    private var scheme: ColorScheme?
    private var probe: NSView?

    init() throws {
        disk = try OrdinaryLibraryWorkspaceFixture()
        preferences = try AppPreferences.ordinaryWindow()
        suite = try #require(preferences.ordinaryWindowSuite)
        defaults = try #require(UserDefaults(suiteName: suite))
        preferences.appearance = .light
        preferences.language = .english
        outside.isReleasedWhenClosed = false
        outside.appearance = NSAppearance(named: .aqua)
        host = try delegate.installOrdinaryWorkspaceCandidate(slot: disk.slot, preferences: preferences, registry: registry)
    }

    func show() throws -> NSWindow {
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow), content = try #require(window.contentView)
        let container = try #require(content.superview)
        let witness = NSHostingView(rootView: SwiftUIPreferenceSchemeProbe { [weak self] in self?.scheme = $0 })
        witness.frame = NSRect(x: 1, y: 1, width: 1, height: 1)
        container.addSubview(witness, positioned: .above, relativeTo: content)
        probe = witness
        return window
    }

    func close() {
        host.session.commandBuffer.text = ""
        _ = host.prepareToTerminate()
        probe?.removeFromSuperview()
        if let window = host.window.hostedWindow { SystemPageHost.release(window) }
        SystemPageHost.release(outside)
        registry.reset()
        defaults.removePersistentDomain(forName: suite)
        NSApp.setActivationPolicy(activation)
    }

    func expectAppearance(_ value: AppAppearance) async throws {
        let window = try #require(host.window.hostedWindow)
        try await SystemPageHost.settle(window)
        let explicit: NSAppearance.Name? = value == .dark ? .darkAqua : value == .light ? .aqua : nil
        let expected = explicit ?? NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        #expect(preferences.appearance == value && window.appearance?.name == explicit)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected)
        #expect(scheme == (expected == .darkAqua ? .dark : .light))
        #expect(outside.appearance?.name == .aqua && NSApp.appearance == processAppearance)
    }

    func enter(_ source: String) async throws {
        let window = try #require(host.window.hostedWindow)
        try await SystemPageHost.settle(window)
        let key: String.LocalizationValue = host.session.workspace == nil ? "library.command" : "content.search.currentList"
        let localized = L10n.string(key, locale: preferences.resolvedLocale)
        let field = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }
            .first { $0.placeholderString == localized })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
    }

    func openSettings() async throws {
        let window = try #require(host.window.hostedWindow)
        host.session.navigation.revealTab(.settings)
        try await SystemPageHost.settle(window)
        #expect(host.session.navigation.selectedTab == .settings)
        let locale = preferences.resolvedLocale.identifier
        _ = try MenuButtonTestSupport.menu("settings.look", locale: locale, in: window)
        _ = try MenuButtonTestSupport.menu("settings.language", locale: locale, in: window)
        let ids = NativeSyntaxUI.identifiers(in: window)
        #expect(!ids.contains("settings.controlsPreview") && !ids.contains("settings.login.openSystem"))
    }

    func openSettingsAfterLeaving() async throws {
        host.session.navigation.revealTab(.allItems)
        try await openSettings()
    }

    func pick(_ key: String, label: String) async throws {
        let window = try #require(host.window.hostedWindow), locale = preferences.resolvedLocale.identifier
        let control = try MenuButtonTestSupport.menu(key, locale: locale, in: window)
        let menu = try await MenuButtonTestSupport.openAndEscape(control, in: window)
        try MenuButtonTestSupport.dispatch(MenuButtonTestSupport.localized(label, locale), in: menu)
        // 让菜单动作触发的 SwiftUI 更新自然经过 run loop，避免在同一调用栈强制布局。
        try await Task.sleep(for: .milliseconds(180))
    }

    func freezeOption(_ label: String) throws -> (item: NSMenuItem, menu: NSMenu, target: NSObject, action: Selector) {
        let window = try #require(host.window.hostedWindow), locale = preferences.resolvedLocale.identifier
        let picker = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? NSPopUpButton }
            .first { $0.accessibilityLabel() == MenuButtonTestSupport.localized("settings.look", locale) })
        let menu = try #require(picker.menu)
        let item = try #require(menu.item(withTitle: MenuButtonTestSupport.localized(label, locale)))
        let target = try #require(item.target as? NSObject), action = try #require(item.action)
        return (item, menu, target, action)
    }

    func requireStaleOption(_ old: (item: NSMenuItem, menu: NSMenu, target: NSObject, action: Selector), label: String,
                            expected: AppAppearance) async throws {
        let window = try #require(host.window.hostedWindow)
        try await SystemPageHost.settle(window)
        let current = try freezeOption(label)
        let applied = host.session.registry.historyStore.appliedEntries
        #expect(current.menu !== old.menu && current.target !== old.target)
        _ = old.target.perform(old.action, with: old.item)
        #expect(preferences.appearance == expected && host.session.registry.historyStore.appliedEntries == applied)
    }
}

private struct SwiftUIPreferenceSchemeProbe: View {
    @Environment(\.colorScheme) private var scheme
    let observe: (ColorScheme) -> Void

    var body: some View {
        Color.clear.onChange(of: scheme, initial: true) { _, value in observe(value) }
    }
}

@MainActor private struct PreferenceMountTicket {
    private let theme: AppearanceLanguageAction
    private let undo: CoreBusinessHistoryAction
    private let picker: (LocalPreferenceValue, AppearanceLanguageAction.Kind) -> String?
    private let registry: ActionRegistry
    private let buffer: CoreCommandBuffer

    init(_ session: OrdinaryLibraryWorkspaceSession) throws {
        registry = session.registry
        buffer = session.commandBuffer
        theme = try #require(registry.action(for: "pref.theme") as? AppearanceLanguageAction)
        undo = try #require(registry.action(for: .undo) as? CoreBusinessHistoryAction)
        picker = try #require(session.mountedPreferenceChoice())
    }

    func checkStale(_ session: OrdinaryLibraryWorkspaceSession, prefs: AppPreferences) throws {
        let original = prefs.appearance
        let history = session.registry.historyStore, applied = history.appliedEntries, undone = history.undoneEntries
        let staleCommands: [(any CoreCommandAction, String)] = [(theme, "/theme dark"), (undo, "/undo --scope app")]
        for (action, source) in staleCommands {
            guard case .command(let pipeline) = try CommandParser.parse(source) else { throw CoreContentFailure.invalidTarget }
            let step = try #require(CommandBinder.bind(pipeline, registrations: [action.registration]).steps.first)
            buffer.text = source
            if buffer !== session.commandBuffer { session.commandBuffer.text = "Keep later input" }
            let later = session.commandBuffer.text
            #expect(!(try action.performCommand(step, source: source)).success)
            #expect(session.commandBuffer.text == later)
        }
        #expect(throws: CoreContentFailure.self) {
            _ = try theme.perform(arguments: .init(rawInput: "/theme dark", commandName: "theme", positional: ["dark"]), context: .init())
        }
        #expect(picker(.appearance(.dark), .theme) != nil && prefs.appearance == original)
        #expect(history.appliedEntries == applied && history.undoneEntries == undone)
    }
}

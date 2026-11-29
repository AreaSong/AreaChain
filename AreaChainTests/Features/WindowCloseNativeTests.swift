import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct WindowCloseNativeTests {
    private static var retainedContainers: [ModelContainer] = []

    @Test(arguments: ["en", "zh-Hans"])
    func nativeReturnClosesTheOwnedWorkspaceAndReopensTheSameSession(language: String) async throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        let item = try f.seedTask("Synthetic retained item")
        let container = try AppStartup.memoryContainer()
        Self.retainedContainers.append(container)
        let preferences = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.WindowClose." + UUID().uuidString)))
        preferences.language = language == "en" ? .english : .chinese
        preferences.appearance = language == "en" ? .light : .dark
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let getRoot = {
            AnyView(MainSplitWorkspaceView(isolatedCore: f.workspace.navigation, workspace: f.workspace)
                .appChrome(prefs: preferences).modelContainer(container))
        }
        let original = AppWindows.workspaceViewProvider
        AppWindows.workspaceViewProvider = getRoot
        defer { AppWindows.workspaceViewProvider = original }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let owner = PanelWindowController(titleKey: "window.workspace", size: size, minSize: size,
                                          preferences: preferences, registry: registry, root: getRoot)
        defer {
            if let window = owner.hostedWindow { window.close(); SystemPageHost.release(window) }
            registry.reset()
        }
        owner.installManagedCloseWorkspace(f.workspace)
        owner.show()
        let window = try #require(owner.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let source = language == "en" ? "/window close @current" : "/窗口 关闭 @current"
        let locale = Locale(identifier: language)
        f.task.session.createTitle = "Synthetic draft"
        try submit(source, in: window, locale: locale)
        try await SystemPageHost.settle(window)
        #expect(owner.isOpen && window.isVisible && window.attachedSheet == nil)
        #expect(f.task.session.commandDraft == source && f.task.session.messageKey == "window.close.blocked")
        f.task.session.createTitle = ""
        try submit(source, in: window, locale: locale)
        #expect(!owner.isOpen && !window.isVisible && f.task.session.commandDraft.isEmpty)
        owner.show()
        try await SystemPageHost.settle(window)
        #expect(owner.hostedWindow === window && owner.isOpen && window.isVisible)
        let found = try f.task.store.readTask(item.occurrence.reference)
        #expect(found == item)
        f.task.session.createTitle = "Native close retains this"
        try #require(window.standardWindowButton(.closeButton)).performClick(nil)
        #expect(!owner.isOpen && f.task.session.createTitle == "Native close retains this")
        owner.show()
        #expect(owner.isOpen && f.task.session.createTitle == "Native close retains this")
    }

    @Test func diaryNativeSheetKeepsNewEditsAndFailedSaves() async throws {
        let f = try await PrivacyFixture.make()
        defer { f.cleanup() }
        Self.retainedContainers.append(f.container)
        var attempts = 0, fail = true
        let session = DiaryEditorSession(source: .draft(BoardComposerDraft(), dayKey: "2026-10-01"), context: f.context,
            vault: f.vault, attachmentStore: f.files, commit: { context in
                attempts += 1
                if fail { throw CocoaError(.fileWriteNoPermission) }
                try context.save()
            })
        let owner = DiaryWindowController(session: session), window = owner.window
        defer { window.close() }
        owner.show(activate: false)
        try await NativeSyntaxUI.prepareFocus(in: window)
        session.text = "Synthetic first draft"
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register(WindowCloseAction(scope: .registered(owner.registry)))
        let command = "/win-close --target " + owner.windowID
        #expect(!actions.executeCLI(command, context: .init(confirmed: true)).isSuccess)
        #expect(window.attachedSheet == nil && window.isVisible && attempts == 0)
        let target = try #require(ManagedWindowTarget(owner))
        let closeButton = try #require(window.standardWindowButton(.closeButton))
        closeButton.performClick(nil)
        let oldSheet = try #require(window.attachedSheet)
        session.title = "Synthetic later title"
        window.endSheet(oldSheet, returnCode: .alertFirstButtonReturn)
        try await SystemPageHost.settle(window)
        #expect(attempts == 0 && window.isVisible && session.title == "Synthetic later title")

        closeButton.performClick(nil)
        let failing = try #require(window.attachedSheet)
        window.endSheet(failing, returnCode: .alertFirstButtonReturn)
        try await SystemPageHost.settle(window)
        #expect(attempts == 1 && window.isVisible && session.hasUnsavedChanges && session.issue == .failed)
        closeButton.performClick(nil)
        let cancel = try #require(window.attachedSheet)
        window.endSheet(cancel, returnCode: .alertThirdButtonReturn)
        try await SystemPageHost.settle(window)
        #expect(attempts == 1 && window.isVisible)
        fail = false
        closeButton.performClick(nil)
        let saved = try #require(window.attachedSheet)
        window.endSheet(saved, returnCode: .alertFirstButtonReturn)
        try await SystemPageHost.settle(window)
        #expect(attempts == 2 && !owner.isOpen && !window.isVisible && session.entryID != nil)
        #expect(throws: ManagedWindowFailure.self) { try target.resolve() }
    }

    @Test func diaryDiscardRequiresTheOriginalMount() async throws {
        let f = try await PrivacyFixture.make()
        defer { f.cleanup() }
        Self.retainedContainers.append(f.container)
        let session = DiaryEditorSession(source: .draft(BoardComposerDraft(), dayKey: "2026-10-01"),
            context: f.context, vault: f.vault, attachmentStore: f.files)
        let owner = DiaryWindowController(session: session), window = owner.window
        defer { window.close() }
        owner.show(activate: false)
        try await NativeSyntaxUI.prepareFocus(in: window)
        session.text = "Synthetic draft"
        let button = try #require(window.standardWindowButton(.closeButton))
        button.performClick(nil)
        let stale = try #require(window.attachedSheet)
        owner.markWindowClosedInRegistry()
        owner.attachHostedWindow(window)
        window.endSheet(stale, returnCode: .alertSecondButtonReturn)
        try await SystemPageHost.settle(window)
        #expect(owner.isOpen && window.isVisible && session.hasUnsavedChanges)
        button.performClick(nil)
        let current = try #require(window.attachedSheet)
        window.endSheet(current, returnCode: .alertSecondButtonReturn)
        try await SystemPageHost.settle(window)
        #expect(!owner.isOpen && !window.isVisible && session.entryID == nil)
    }

    @Test func legacyWorkspaceProtectsItsComposerAndTheOriginatingCommand() async throws {
        let f = try UnifiedSearchProductionFixture()
        let production = UnifiedSearchProduction()
        defer { production.stop(center: f.center); f.cleanup() }
        production.start(center: f.center) { f.services() }
        let assembly = try #require(production.assembly)
        let controller = try #require(assembly.workspace)
        f.navigation.selectedTab = .today
        let root = { AnyView(UnifiedSearchWorkspaceRoot(production: production).appChrome(prefs: f.preferences).modelContainer(f.container)) }
        let oldProvider = AppWindows.workspaceViewProvider
        AppWindows.workspaceViewProvider = root
        defer { AppWindows.workspaceViewProvider = oldProvider }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let owner = PanelWindowController(titleKey: "window.workspace", size: DaybookMetrics.Window.workspaceSize,
            preferences: f.preferences, registry: registry, root: root)
        defer {
            if let window = owner.hostedWindow { window.close(); SystemPageHost.release(window) }
            registry.reset()
        }
        owner.show()
        let window = try #require(owner.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try #require(window.isKeyWindow)
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register(WindowCloseAction(scope: .registered(registry)))
        let source = "/win-close"
        let command = try #require(controller.publishOperation(text: source))
        try await SystemPageHost.settle(window)
        f.navigation.todayDraft = "Synthetic legacy capture"
        let context = ActionContext(activeWindowID: owner.windowID)
        let close = { controller.cliSession.execute(text: source, context: context, controller: controller, source: command, registry: actions) }
        #expect(!close().isSuccess)
        #expect(owner.isOpen && window.attachedSheet == nil && f.navigation.todayDraft == "Synthetic legacy capture")
        f.navigation.todayDraft = ""
        #expect(!actions.executeCLI(source, context: context).isSuccess)
        #expect(owner.isOpen && controller.buffer.text == source)
        #expect(close().isSuccess)
        #expect(!owner.isOpen && controller.buffer.text.isEmpty)
    }

    @Test func quickEntryBlocksWhitespaceAndNativeCompositionUntilExplicitCancellation() async throws {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let owner = QuickEntryPanelController(registry: registry)
        defer { owner.hide(); registry.reset() }
        owner.show()
        let window = try #require(owner.hostedWindow)
        try await SystemPageHost.settle(window)
        try #require(window.isKeyWindow)
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register(WindowCloseAction(scope: .registered(registry)))
        owner.draft.text = " "
        #expect(!actions.executeCLI("/win-close", context: .init()).isSuccess)
        #expect(owner.draft.text == " " && window.isVisible)
        owner.draft.text = ""
        let field = try #require(fields(in: window.contentView).first { $0.isEditable })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("准备", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        #expect(!actions.executeCLI("/win-close", context: .init()).isSuccess)
        #expect(editor.hasMarkedText() && owner.isOpen)
        editor.unmarkText()
        owner.draft.text = "Synthetic explicit dismissal"
        try #require(window.standardWindowButton(.closeButton)).performClick(nil)
        #expect(!owner.isOpen && !window.isVisible && owner.draft.text.isEmpty)
        owner.show()
        #expect(owner.hostedWindow === window && owner.draft.text.isEmpty)
        #expect(actions.executeCLI("/win-close", context: .init()).isSuccess)
        #expect(!owner.isOpen && !window.isVisible)
    }

    private func submit(_ source: String, in window: NSWindow, locale: Locale) throws {
        let placeholder = L10n.string("content.search.currentList", locale: locale)
        let field = try #require(fields(in: window.contentView).first { $0.placeholderString == placeholder && !$0.visibleRect.isEmpty })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(key)
    }

    private func fields(in root: NSView?) -> [NSTextField] {
        guard let root else { return [] }
        return (root as? NSTextField).map { [$0] } ?? root.subviews.flatMap { fields(in: $0) }
    }
}

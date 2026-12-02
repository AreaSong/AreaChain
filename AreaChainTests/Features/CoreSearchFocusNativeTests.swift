import AppKit
import ApplicationCore
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreSearchFocusNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func menuShortcutAndCommandUseTheMountedFieldWithoutOpeningTheSlot(language: String) async throws {
        let fixture = try FocusFixture(language: language)
        defer { fixture.close() }
        fixture.chooseMenu()
        let window = try #require(fixture.host.window.hostedWindow)
        let immediate = fixture.focusState(in: window)
        if language == "zh-Hans" { window.setContentSize(fixture.host.window.minimumContentSize) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let session = fixture.host.session
        let field = try fixture.field(in: window, key: "library.command")
        let report = "menu-return: \(immediate)\nsettled: \(fixture.focusState(in: window))"
        Attachment.record(Data(report.utf8), named: "search-focus-opening-\(language).txt")
        let editor = try fixture.editor(field, in: window, phase: "从关闭窗口的菜单首次聚焦")
        #expect(session.workspace == nil && session.work == nil)
        #expect(try fixture.libraryContents() == fixture.originalContents)

        let original = "/library open"
        editor.insertText(original, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        let selection = NSRange(location: 2, length: 4)
        editor.setSelectedRange(selection)
        let canUndo = editor.undoManager?.canUndo
        fixture.chooseMenu()
        #expect(window.firstResponder === editor && editor.selectedRange() == selection)
        #expect(editor.undoManager?.canUndo == canUndo)
        try #require(window.makeFirstResponder(nil))
        try await fixture.pressSearch(in: window)
        let restored = try fixture.editor(field, in: window, phase: "本窗口快捷键聚焦")
        #expect(restored.selectedRange() == selection && session.commandBuffer.text == original)
        #expect(session.workspace == nil && session.work == nil)

        let action = try fixture.action()
        let source = session.commandBuffer.capture(original)
        try #require(window.makeFirstResponder(nil))
        session.commandBuffer.text = "/later input"
        try await SystemPageHost.settle(window)
        session.commandBuffer.text = original
        try await SystemPageHost.settle(window)
        #expect(!action.invoke(command: source).success && session.commandBuffer.text == original)
        fixture.chooseMenu()
        #expect(try fixture.editor(field, in: window, phase: "同字节重新输入后的菜单聚焦").selectedRange() != selection)

        try await fixture.enter(language == "en" ? "/focus-search" : "/聚焦搜索", field: field, in: window)
        #expect(session.messageKey == "search.focus.succeeded" && session.commandBuffer.text.isEmpty)
        _ = try fixture.editor(field, in: window, phase: "完整命令执行后仍是原搜索编辑器")
        #expect(session.workspace == nil)
        #expect(try fixture.libraryContents() == fixture.originalContents)
    }

    @Test func windowPortLibraryAndMarkedTextProtectTheOriginalFocusTarget() async throws {
        let fixture = try FocusFixture(language: "zh-Hans")
        defer { fixture.close() }
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let session = fixture.host.session
        let empty = try fixture.action()
        let closedField = try fixture.field(in: window, key: "library.command")
        try await fixture.enter("/library create", field: closedField, in: window)
        await session.work?.value
        try await SystemPageHost.settle(window)
        #expect(!empty.invoke().success)
        let workspace = try #require(session.workspace)
        try await verifyDraftAndComposition(workspace, fixture: fixture, in: window)
        try await verifyOtherWindow(fixture, in: window)

        let action = try fixture.action()
        try await rejectDuringSynchronousFocus(workspace, fixture: fixture, in: window)
        let oldPort = try #require(action.capture())
        workspace.tasks.installReplacementPort(workspace.tasks.port)
        try await SystemPageHost.settle(window)
        #expect(!action.invoke(ticket: oldPort).success && action.invoke().success)
        let oldMount = try #require(action.capture())
        let navigation = workspace.navigation
        let field = try fixture.field(in: window, key: "content.search.currentList")
        try await fixture.enter("/window close @current", field: field, in: window)
        try #require(!window.isVisible && session.workspace === workspace)
        #expect(!action.invoke(ticket: oldMount).success)
        fixture.chooseMenu()
        let reopened = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: reopened)
        try await SystemPageHost.settle(reopened)
        let reopenedField = try fixture.field(in: reopened, key: "content.search.currentList")
        _ = try fixture.editor(reopenedField, in: reopened)
        #expect(!action.invoke(ticket: oldMount).success && navigation.selectedTab == .diary)
        try await fixture.enter("/library close", field: reopenedField, in: reopened)
        try await SystemPageHost.settle(reopened)
        #expect(session.workspace == nil && !action.invoke().success)
        try await fixture.pressSearch(in: reopened)
        _ = try fixture.editor(fixture.field(in: reopened, key: "library.command"), in: reopened)
    }

    @Test func closingTheActualPageHelpKeepsFocusAndLateOpeningCannotTakeLaterInput() async throws {
        let fixture = try FocusFixture(language: "en")
        defer { fixture.close() }
        let session = fixture.host.session
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session)
        await session.work?.value
        let workspace = try #require(session.workspace)
        workspace.navigation.selectedTab = .gantt
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow as? WorkspacePanelWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let field = try fixture.field(in: window, key: "content.search.currentList")
        let search = try #require(workspace.search)
        let criteria = ContentSearchQuery(library: workspace.library, text: "", types: [.record])
        await search.search(criteria, immediately: true)?.value
        try #require(window.makeFirstResponder(field))
        let editor = try fixture.editor(field, in: window)
        let text = "/later action"
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        let selection = NSRange(location: 2, length: 4)
        editor.setSelectedRange(selection)
        try await SystemPageHost.settle(window)
        let source = try #require(workspace.pageHelpSource)
        try #require(window.makeFirstResponder(nil))
        let help = try NativeSyntaxUI.frame("syntax.workspace.help.bounds", in: window)
        try await SurfaceEventTestSupport.click(NSPoint(x: help.midX, y: help.midY), in: window, delivery: "queue")
        try #require(workspace.navigation.pageHelp.presentation(for: source) != nil)
        try #require(window.isKeyWindow, Comment(rawValue: fixture.focusState(in: window)))
        try #require(fixture.host.focusSearch())
        try await SystemPageHost.settle(window)
        #expect(try fixture.editor(field, in: window, phase: "原生说明关闭后").selectedRange() == selection)
        #expect(workspace.navigation.pageHelp.presentation(for: source) == nil)
        #expect(session.commandBuffer.text == text && search.query == criteria)
        try await verifyOpeningStopsForNewInputOrResponder(workspace, fixture: fixture, field: field, in: window)
        #expect(session.commandBuffer.text == text && search.query == criteria)
    }

    private func verifyOpeningStopsForNewInputOrResponder(_ workspace: CoreWorkspaceSession, fixture: FocusFixture,
                                                          field: DaybookAppKitTextField, in window: WorkspacePanelWindow) async throws {
        try #require(window.makeFirstResponder(nil))
        let mounted = try #require(window.coreSearchFocusField)
        let action = try fixture.action()
        let buffer = workspace.tasks.commandBuffer
        let text = buffer.text
        func arm() throws -> CoreSearchFocusOpening {
            window.coreSearchFocusField = nil
            action.deferAfterOpening(window, navigation: workspace.navigation)
            return try #require(window.coreSearchFocusOpening)
        }

        _ = try arm()
        buffer.text = "/a later generation"
        buffer.text = text
        window.coreSearchFocusField = mounted
        try await SystemPageHost.settle(window)
        #expect(window.coreSearchFocusOpening == nil && field.currentEditor() == nil)

        let newEditor = NSTextView(frame: .init(x: 4, y: 4, width: 120, height: 35))
        window.contentView?.addSubview(newEditor)
        defer { newEditor.removeFromSuperview() }
        _ = try arm()
        try #require(window.makeFirstResponder(newEditor))
        window.coreSearchFocusField = mounted
        try await SystemPageHost.settle(window)
        #expect(window.coreSearchFocusOpening == nil && window.firstResponder === newEditor && field.currentEditor() == nil)

        try #require(window.makeFirstResponder(nil))
        let expired = try arm()
        try await Task.sleep(for: .milliseconds(1100))
        #expect(window.coreSearchFocusOpening == nil && !expired.accepts())
        window.coreSearchFocusField = mounted
        try await SystemPageHost.settle(window)
        #expect(field.currentEditor() == nil && buffer.text == text)
    }

    private func verifyDraftAndComposition(_ workspace: CoreWorkspaceSession, fixture: FocusFixture, in window: NSWindow) async throws {
        workspace.navigation.selectedTab = .diary
        let draft = workspace.records.creator
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Retained body", before: nil), to: draft.document)
        try await SystemPageHost.settle(window)
        let body = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? NSTextView }.first {
            !$0.isFieldEditor && $0.isEditable && $0.string == "Retained body"
        })
        try #require(window.makeFirstResponder(body))
        body.setSelectedRange(.init(location: 2, length: 4))
        let selection = body.selectedRange()
        body.setMarkedText("组词", selectedRange: .init(location: 2, length: 0), replacementRange: body.selectedRange())
        try #require(body.hasMarkedText())
        #expect(!fixture.host.focusSearch() && window.firstResponder === body && body.hasMarkedText())
        body.unmarkText()
        body.setSelectedRange(selection)
        let text = body.string, canUndo = body.undoManager?.canUndo
        try await fixture.pressSearch(in: window)
        let field = try fixture.field(in: window, key: "content.search.currentList")
        _ = try fixture.editor(field, in: window)
        #expect(draft.document.isDirty && workspace.navigation.selectedTab == .diary)
        #expect(body.string == text && body.selectedRange() == selection && body.undoManager?.canUndo == canUndo)

        let search = try #require(workspace.search)
        let filters = ContentSearchQuery(library: workspace.library, text: "", types: [.record])
        await search.search(filters, immediately: true)?.value
        try await fixture.enter("/focus-search", field: field, in: window)
        #expect(workspace.tasks.commandDraft.isEmpty && workspace.tasks.messageKey == "search.focus.succeeded")
        #expect(search.query == filters && workspace.navigation.selectedTab == .diary)
        _ = try fixture.editor(field, in: window)
        #expect(workspace.records.discardCreator())
    }

    func verifyOtherWindow(_ fixture: FocusFixture, in window: NSWindow,
                                   shortcut: ShortcutChord = ShortcutAction.search.defaultChord) async throws {
        let outside = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 320, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        defer { SystemPageHost.release(outside) }
        let view = OutsideEditor(frame: outside.contentView?.bounds ?? .zero)
        view.shortcut = shortcut
        outside.contentView?.addSubview(view)
        outside.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: outside)
        try #require(outside.makeFirstResponder(view))
        if shortcut == ShortcutAction.search.defaultChord { try await fixture.pressSearch(in: outside) }
        else { try await fixture.press(key: UInt16(shortcut.keyCode), text: "k", flags: [.command, .shift], in: outside) }
        fixture.chooseMenu()
        #expect(outside.isKeyWindow && outside.firstResponder === view && !window.isKeyWindow)
        #expect(view.searchKeys == 1)
        window.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: window)
    }

    private func rejectDuringSynchronousFocus(_ workspace: CoreWorkspaceSession, fixture: FocusFixture, in window: NSWindow) async throws {
        let panel = try #require(window as? WorkspacePanelWindow)
        let field = try fixture.field(in: window, key: "content.search.currentList")
        let mount = try #require(panel.coreSearchFocusField)
        let nativeFocus = try #require(field.focusForCommand)
        let buffer = workspace.tasks.commandBuffer
        buffer.text = "/focus-search"
        try await SystemPageHost.settle(window)
        let command = buffer.capture(buffer.text)
        var closed = false
        panel.coreSearchFocusField = CoreSearchFocusField(field, context: mount.context) { closed = true }
        field.focusForCommand = {
            let focused = nativeFocus()
            workspace.tasks.installReplacementPort(workspace.tasks.port)
            return focused
        }
        defer { field.focusForCommand = nativeFocus }
        #expect(!(try fixture.action()).invoke(command: command).success && !closed && buffer.matches(command))
        try await SystemPageHost.settle(window)
    }

    private final class OutsideEditor: NSTextView {
        private(set) var searchKeys = 0
        var shortcut = ShortcutAction.search.defaultChord

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard shortcut.matches(event) else { return super.performKeyEquivalent(with: event) }
            searchKeys += 1
            return true
        }

        override func keyDown(with event: NSEvent) {
            if !performKeyEquivalent(with: event) { super.keyDown(with: event) }
        }
    }

    @MainActor final class FocusFixture {
        let disk: OrdinaryLibraryWorkspaceFixture
        let delegate: AppDelegate
        let host: OrdinaryLibraryWorkspaceHost
        let registry: WindowRegistry
        let preferences: AppPreferences
        let originalContents: [String]
        let activation: NSApplication.ActivationPolicy

        init(language: String) throws {
            disk = try OrdinaryLibraryWorkspaceFixture()
            originalContents = try FileManager.default.contentsOfDirectory(atPath: disk.libraryRoot.path)
            delegate = AppDelegate()
            preferences = try AppPreferences.ordinaryWindow()
            preferences.language = language == "en" ? .english : .chinese
            preferences.appearance = language == "en" ? .light : .dark
            registry = WindowRegistry(activationPolicyHandler: { _ in })
            host = try delegate.installOrdinaryWorkspaceCandidate(slot: disk.slot, preferences: preferences, registry: registry)
            activation = NSApp.activationPolicy()
        }

        func close() {
            _ = host.session.workspace?.records.discardCreator()
            host.session.commandBuffer.text = ""
            _ = host.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            if let suite = preferences.ordinaryWindowSuite { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
            NSApp.setActivationPolicy(activation)
        }

        func chooseMenu() {
            let menu = NSMenu()
            let item = NSMenuItem(title: L10n.string("shortcut.search", locale: preferences.resolvedLocale),
                action: #selector(AppDelegate.focusOrdinaryWorkspaceSearch(_:)), keyEquivalent: "")
            item.target = delegate
            menu.addItem(item)
            menu.performActionForItem(at: 0)
        }

        func field(in window: NSWindow, key: String) throws -> DaybookAppKitTextField {
            let placeholder = L10n.string(String.LocalizationValue(key), locale: preferences.resolvedLocale)
            let fields = SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.filter {
                $0.placeholderString == placeholder && !$0.isHiddenOrHasHiddenAncestor
            }
            try #require(fields.count == 1)
            return try #require(fields.first)
        }

        func editor(_ field: DaybookAppKitTextField, in window: NSWindow, phase: String = "当前窗口") throws -> NSTextView {
            let editor = try #require(field.currentEditor() as? NSTextView, Comment(rawValue: phase + " " + focusState(in: window)))
            try #require(window.firstResponder === editor)
            return editor
        }

        func focusState(in window: NSWindow) -> String {
            let panel = window as? WorkspacePanelWindow
            let mount = panel?.coreSearchFocusField
            let active = host.session.registry.action(for: CoreSearchFocusAction.actionID) as? CoreSearchFocusAction
            let canCapture = active?.capture() != nil
            let editor = mount?.view?.currentEditor()
            let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            return "window=\(window.windowNumber) key=\(window.isKeyWindow) mount=\(mount?.view != nil) " +
                "registered=\(active != nil && active === panel?.coreSearchFocusAction) qualified=\(canCapture) " +
                "responder=\(responder) ownsEditor=\(editor != nil && window.firstResponder === editor)"
        }

        func action() throws -> CoreSearchFocusAction {
            try #require(host.session.registry.action(for: CoreSearchFocusAction.actionID) as? CoreSearchFocusAction)
        }

        func pressSearch(in window: NSWindow) async throws {
            let chord = ShortcutAction.search.defaultChord
            try await press(key: UInt16(chord.keyCode), text: "f", flags: .command, in: window)
        }

        func press(key: UInt16, text: String, flags: NSEvent.ModifierFlags, in window: NSWindow, direct: Bool = false) async throws {
            try #require(window.isKeyWindow)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: key))
            if direct { window.sendEvent(event) } else { NSApp.postEvent(event, atStart: false) }
            try await SystemPageHost.settle(window)
        }

        func enter(_ text: String, field: DaybookAppKitTextField, in window: NSWindow) async throws {
            try #require(window.makeFirstResponder(field))
            let editor = try editor(field, in: window)
            editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
            NSApp.postEvent(try PickerNativeTestSupport.key(code: 36, chars: "\r", in: window), atStart: false)
            try await SystemPageHost.settle(window)
        }

        func libraryContents() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: disk.libraryRoot.path).sorted()
        }
    }
}

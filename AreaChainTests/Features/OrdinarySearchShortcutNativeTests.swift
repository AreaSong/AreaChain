import AppKit
import ApplicationCore
import Testing
@testable import AreaChain

extension CoreSearchFocusNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func searchShortcutRecordingAndCommandsUseOneBindingAcrossWindowAndLibraryMounts(language: String) async throws {
        let fixture = try FocusFixture(language: language)
        defer { fixture.close() }
        let session = fixture.host.session
        let store = try #require(fixture.preferences.ordinarySearchShortcut)
        let suite = try #require(fixture.preferences.ordinaryWindowSuite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(Data([1, 1, 0x01, 1, 0]), forKey: OrdinarySearchShortcut.key)
        _ = store.capture()
        #expect(store.chord == nil)
        let custom = ShortcutChord(keyCode: 0x28, modifiers: ShortcutModifier.command | ShortcutModifier.shift)
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow)
        if language == "zh-Hans" { window.setContentSize(fixture.host.window.minimumContentSize) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let field = try fixture.field(in: window, key: "library.command")
        try await fixture.enter("/tab shortcuts", field: field, in: window)
        #expect(session.navigation.selectedTab == .shortcuts)
        try await fixture.enter("/search shortcut reset", field: field, in: window)
        #expect(store.value == .standard && !session.registry.historyStore.canUndo)
        try await fixture.enter("/undo --scope app", field: field, in: window)
        #expect(session.messageKey == "pref.feedback.noUndo" && session.commandBuffer.text == "/undo --scope app")
        _ = try NativeSyntaxUI.frame("syntax.settings.preference.feedback", in: window)
        session.commandBuffer.text = ""
        try await recordSearchShortcut(custom, fixture: fixture, window: window)
        #expect(store.value == .custom(custom))
        #expect(fixture.delegate.ordinarySearchMenuLabel.contains(custom.displayName(locale: fixture.preferences.resolvedLocale)))

        try #require(window.makeFirstResponder(nil))
        try await fixture.pressSearch(in: window)
        #expect(field.currentEditor() == nil)
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: window)
        _ = try fixture.editor(field, in: window)

        let conflict = "/search shortcut set --key Z --modifiers command"
        try await fixture.enter(conflict, field: field, in: window)
        #expect(session.commandBuffer.text == conflict && store.value == .custom(custom))
        #expect(session.messageKey == OrdinarySearchShortcutResult.conflict.messageKey)
        let disable = language == "en" ? "/search shortcut disable" : "/搜索 快捷键 停用"
        try await fixture.enter(disable, field: field, in: window)
        #expect(store.value == .disabled && session.commandBuffer.text.isEmpty)
        try #require(window.makeFirstResponder(nil))
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: window)
        #expect(field.currentEditor() == nil)
        fixture.chooseMenu()
        _ = try fixture.editor(field, in: window)
        try await fixture.enter("/focus-search", field: field, in: window)
        #expect(session.commandBuffer.text.isEmpty && session.messageKey == "search.focus.succeeded")
        try await fixture.enter("/undo --scope app", field: field, in: window)
        #expect(store.value == .custom(custom))
        try await fixture.enter("/redo --scope app", field: field, in: window)
        #expect(store.value == .disabled)
        try await fixture.enter("/search shortcut reset", field: field, in: window)
        #expect(store.value == .standard && session.commandBuffer.text.isEmpty)
        try await fixture.enter("/search shortcut set --key K --modifiers command+shift", field: field, in: window)
        #expect(store.value == .custom(custom))

        try await fixture.enter("/library create", field: field, in: window)
        await session.work?.value
        try await SystemPageHost.settle(window)
        let workspace = try #require(session.workspace)
        try await verifyLoadedShortcutFeedback(workspace, fixture: fixture, window: window, conflict: conflict, custom: custom)
        try await verifyEditorKeepsCompositionAndUndo(workspace, fixture: fixture, window: window)
        try await verifyOtherWindow(fixture, in: window, shortcut: custom)
        try #require(workspace.records.discardCreator())
        let current = try fixture.field(in: window, key: "content.search.currentList")
        try await fixture.enter("/window close @current", field: current, in: window)
        try #require(!window.isVisible)
        fixture.host.show()
        let reopened = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: reopened)
        try await SystemPageHost.settle(reopened)
        #expect(store.value == .custom(custom) && session.workspace === workspace)
        let mounted = try fixture.field(in: reopened, key: "content.search.currentList")
        try #require(reopened.makeFirstResponder(nil))
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: reopened)
        _ = try fixture.editor(mounted, in: reopened)
    }

    private func verifyLoadedShortcutFeedback(_ workspace: CoreWorkspaceSession, fixture: FocusFixture, window: NSWindow,
                                               conflict: String, custom: ShortcutChord) async throws {
        workspace.navigation.selectedTab = .shortcuts
        try await SystemPageHost.settle(window)
        let loaded = try fixture.field(in: window, key: "content.search.currentList")
        try await fixture.enter(conflict, field: loaded, in: window)
        let session = fixture.host.session
        let action = try #require(session.registry.action(for: CoreSearchShortcutAction.actionID) as? CoreSearchShortcutAction)
        #expect(action.feedback == .conflict && session.commandBuffer.text == conflict && action.store.value == .custom(custom))
        _ = try NativeSyntaxUI.frame("syntax.shortcut.search.setting.feedback", in: window)
        try await fixture.enter("/undo --scope app", field: loaded, in: window)
        #expect(workspace.tasks.messageKey == "pref.feedback.undone" && action.store.value == .standard)
        _ = try NativeSyntaxUI.frame("syntax.settings.preference.feedback", in: window)
        try await fixture.enter("/redo --scope app", field: loaded, in: window)
        #expect(workspace.tasks.messageKey == "pref.feedback.redone" && action.store.value == .custom(custom))
    }

    private func recordSearchShortcut(_ chord: ShortcutChord, fixture: FocusFixture, window: NSWindow) async throws {
        try await clickSearchRecorder(in: window)
        try await fixture.press(key: UInt16(chord.keyCode), text: "k", flags: [.command, .shift], in: window)
        try await clickSearchRecorder(in: window)
        try await fixture.press(key: 53, text: "\u{1b}", flags: [], in: window)
        try await cancelRecordingByLeavingTheWindow(fixture, in: window)
        let session = fixture.host.session
        let action = try #require(session.registry.action(for: CoreSearchShortcutAction.actionID) as? CoreSearchShortcutAction)
        let ticket = try #require(action.captureSetting())
        session.navigation.selectedTab = .allItems
        session.navigation.selectedTab = .shortcuts
        #expect(action.apply(.disabled, setting: ticket) == .stale)
        try await SystemPageHost.settle(window)
    }

    private func clickSearchRecorder(in window: NSWindow) async throws {
        let frame = try NativeSyntaxUI.frame("syntax.shortcut.record.search", in: window)
        let content = try #require(window.contentView)
        try #require(content.bounds.contains(content.convert(frame, from: nil)))
        try await SurfaceEventTestSupport.click(.init(x: frame.midX, y: frame.midY), in: window, delivery: "queue")
    }

    private func cancelRecordingByLeavingTheWindow(_ fixture: FocusFixture, in window: NSWindow) async throws {
        let panel = try #require(window as? WorkspacePanelWindow)
        let store = try #require(fixture.preferences.ordinarySearchShortcut)
        let before = store.published
        try await clickSearchRecorder(in: window)
        try #require(panel.ordinaryShortcutRecording != nil)
        let outside = NSWindow(contentRect: .init(x: 30, y: 30, width: 300, height: 150),
            styleMask: [.titled], backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        defer { SystemPageHost.release(outside) }
        outside.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: outside)
        #expect(panel.ordinaryShortcutRecording == nil)
        window.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await fixture.press(key: 0x26, text: "j", flags: [.command, .shift], in: window)
        #expect(store.published == before)

        try await clickSearchRecorder(in: window)
        try #require(panel.ordinaryShortcutRecording != nil)
        try #require(window.makeFirstResponder(fixture.field(in: window, key: "library.command")))
        #expect(panel.ordinaryShortcutRecording == nil && store.published == before)
    }

    private func verifyEditorKeepsCompositionAndUndo(_ workspace: CoreWorkspaceSession, fixture: FocusFixture, window: NSWindow) async throws {
        workspace.navigation.selectedTab = .diary
        let draft = workspace.records.creator.document
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Shortcut draft", before: nil), to: draft)
        try await SystemPageHost.settle(window)
        let editor = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? NSTextView }.first {
            !$0.isFieldEditor && $0.isEditable && $0.string == "Shortcut draft"
        })
        try #require(window.makeFirstResponder(editor))
        editor.setMarkedText("组词", selectedRange: .init(location: 2, length: 0),
            replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try #require(editor.hasMarkedText())
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: window)
        #expect(window.firstResponder === editor && editor.hasMarkedText())
        editor.unmarkText()
        try await SystemPageHost.settle(window)
        let before = editor.string
        let undo = try #require(editor.undoManager)
        undo.removeAllActions()
        var trace: [String] = []
        func note(_ phase: String) {
            trace.append("\(phase): text=\(editor.string.debugDescription) editorOwnsFocus=\(window.firstResponder === editor) " +
                "canUndo=\(undo.canUndo) canRedo=\(undo.canRedo)")
        }
        defer {
            Attachment.record(Data(trace.joined(separator: "\n").utf8),
                named: "ordinary-search-shortcut-editor-\(fixture.preferences.resolvedLocale.identifier).txt")
        }
        note("baseline")
        editor.breakUndoCoalescing()
        editor.insertText(" more", replacementRange: .init(location: before.utf16.count, length: 0))
        editor.breakUndoCoalescing()
        try await SystemPageHost.settle(window)
        note("after insertion")
        try #require(undo.canUndo)
        try await fixture.press(key: 0x06, text: "z", flags: .command, in: window, direct: true)
        note("after Command-Z")
        #expect(window.firstResponder === editor)
        try #require(editor.string == before)
        try #require(undo.canRedo)
        #expect(draft.isDirty)
        try await fixture.press(key: 0x28, text: "Z", flags: [.command, .shift], in: window, direct: true)
        note("after physical K with character Z")
        #expect(window.firstResponder === editor)
        #expect(editor.string == before + " more")
    }
}

import AppKit
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreBusinessHistoryNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func recordPageSaveAndWorkspaceKeysRestoreTheCompleteMetadataEdit(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedRecord("Original record", body: "Body preserved")
        try #require(f.command(#"/record open "Original record""#))
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: f.workspace, suppliedWindow: window)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try writeRecordField("records.title.optional", text: "Edited record", using: host)
        try writeRecordField("records.day", text: "2001-02-03", using: host)
        window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(window)
        let object = item.metadata.reference.object
        let edited = try f.task.store.readRecord(object)
        #expect(edited?.metadata.title == "Edited record" && edited?.metadata.day.year == 2001 && edited?.document == item.document)
        let history = try #require(f.workspace.businessHistory)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        let restored = try f.task.store.readRecord(object)
        #expect(restored?.metadata.title == item.metadata.title && restored?.metadata.day == item.metadata.day && restored?.document == item.document)
        #expect(f.records.activeDraft?.baseline == restored)
        let redo = try shortcut(in: window, redo: true)
        #expect(window.performKeyEquivalent(with: redo))
        await history.work?.value
        let redone = try f.task.store.readRecord(object)
        #expect(redone?.metadata.title == "Edited record" && redone?.metadata.day.year == 2001 && redone?.document == item.document)
        #expect(history.snapshot?.events.map(\.kind) == [.redo, .undo, .recordEdit, .record])
    }

    private func writeRecordField(_ key: String.LocalizationValue, text: String, using host: CoreTaskNativeHost) throws {
        let label = L10n.string(key, locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        enter(text, in: editor)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func itemButtonAndWorkspaceKeysUseTheSameExecutionHistory(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("History item")
        try f.task.session.refresh()
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: f.workspace, suppliedWindow: window)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let label = L10n.string("core.task.complete", locale: host.locale)
        let button = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityLabel") as? String == label
        })
        try await SettingsButtonTestSupport.reveal(button, in: window)
        try await SettingsButtonTestSupport.click(button, in: window)
        let completed = try f.task.store.readTask(item.occurrence.reference)
        #expect(completed?.occurrence.state == .completed)
        let history = try #require(f.workspace.businessHistory)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        let undone = try f.task.store.readTask(item.occurrence.reference)
        #expect(undone?.occurrence.state == .pending)
        let redo = try shortcut(in: window, redo: true)
        #expect(window.performKeyEquivalent(with: redo))
        await history.work?.value
        let redone = try f.task.store.readTask(item.occurrence.reference)
        #expect(redone?.occurrence.effectiveState == completed?.occurrence.effectiveState)
        #expect(history.snapshot?.events.map(\.kind) == [.redo, .undo, .taskState, .task])
    }

    @Test(arguments: ["en", "zh-Hans"])
    func nativeCommandsUseBusinessHistoryAndCommandZKeepsTextUndo(language: String) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object = try await f.create("Before")
        try await f.command("/collection rename Before --title After")
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: f.workspace, suppliedWindow: window)
        defer { host.close() }
        let history = try #require(f.workspace.businessHistory)
        let field = try await focus(host)
        let initially = try #require(field.currentEditor() as? NSTextView)
        enter(language == "en" ? "/history --limit 2" : "/历史 --limit 2", in: initially)
        host.window.sendEvent(try host.returnEvent())
        await history.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(history.isPresented && history.snapshot?.events.map(\.title).contains("After") == true)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("core.history.panel"))
        history.isPresented = false
        try await verifyTextUndo(host)
        let afterTextUndo = try f.base.task.store.readCollection(object)
        #expect(afterTextUndo?.title == "After" && history.snapshot?.total == 2)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        let afterBusinessUndo = try f.base.task.store.readCollection(object)
        #expect(afterBusinessUndo?.title == "Before" && history.messageKey == "core.history.undone")
        let redo = try shortcut(in: window, redo: true)
        #expect(window.performKeyEquivalent(with: redo))
        await history.work?.value
        let afterBusinessRedo = try f.base.task.store.readCollection(object)
        #expect(afterBusinessRedo?.title == "After" && history.messageKey == "core.history.redone" && history.snapshot?.total == 4)
        let detached = try #require(window.businessHistoryKeys)
        window.contentView = NSView(frame: .zero)
        let staleKey = try shortcut(in: window, redo: false)
        #expect(!detached.perform(staleKey))
        #expect(history.work == nil)
    }

    private func verifyTextUndo(_ host: CoreTaskNativeHost) async throws {
        let textField = try await focus(host)
        let editor = try #require(textField.currentEditor() as? NSTextView)
        editor.breakUndoCoalescing()
        enter("text-only edit", in: editor)
        try await SystemPageHost.settle(host.window)
        try #require(editor.undoManager?.canUndo == true)
        host.window.sendEvent(try shortcut(in: host.window, redo: false))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string != "text-only edit")
        host.window.sendEvent(try shortcut(in: host.window, redo: true))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "text-only edit")
        editor.undoManager?.removeAllActions()
        host.window.sendEvent(try shortcut(in: host.window, redo: false))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "text-only edit")
    }

    private func shortcut(in window: NSWindow, redo: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: redo ? [.command, .shift] : .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: redo ? "Z" : "z", charactersIgnoringModifiers: redo ? "Z" : "z", isARepeat: false, keyCode: 6))
    }

    private func focus(_ host: CoreTaskNativeHost) async throws -> DaybookAppKitTextField {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale) })
        try #require(host.window.makeFirstResponder(field))
        return field
    }

    private func enter(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
    }
}

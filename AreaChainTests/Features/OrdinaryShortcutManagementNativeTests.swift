import AppKit
import ApplicationCore
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryShortcutManagementNativeTests {
    typealias Fixture = CoreSearchFocusNativeTests.FocusFixture

    @Test(arguments: ["en", "zh-Hans"])
    func competingRecordersAndCommandsKeepTheExactOrdinaryBinding(language: String) async throws {
        let fixture = try Fixture(language: language)
        defer { fixture.close() }
        let window = try await open(fixture)
        if language == "zh-Hans" { window.setContentSize(fixture.host.window.minimumContentSize) }
        let field = try fixture.field(in: window, key: "library.command")
        try await fixture.enter("/tab shortcuts", field: field, in: window)
        let session = fixture.host.session
        let prefs = try #require(fixture.preferences.ordinaryShortcuts)
        let search = try #require(prefs[.search]), workspace = try #require(prefs[.openWorkspace])
        let original = search.published
        try await clickRecorder(.search, in: window)
        let first = try #require(window.ordinaryShortcutRecording?.id)
        try await clickRecorder(.openWorkspace, in: window)
        try #require(window.ordinaryShortcutRecording?.id != nil && window.ordinaryShortcutRecording?.id != first)
        try await fixture.press(key: 0x26, text: "j", flags: [.command, .shift], in: window)
        #expect(workspace.chord == .init(keyCode: 0x26, modifiers: ShortcutModifier.command | ShortcutModifier.shift))
        #expect(window.ordinaryShortcutRecording == nil && search.published == original)

        let modify = language == "en" ? "/shortcut disable workspace" : "/快捷键 停用 workspace"
        try await fixture.enter(modify, field: field, in: window)
        #expect(workspace.chord == nil)
        try await fixture.enter("/undo --scope app", field: field, in: window)
        #expect(workspace.chord?.keyCode == 0x26 && session.messageKey == "pref.feedback.undone")
        try await fixture.enter("/redo --scope app", field: field, in: window)
        #expect(workspace.chord == nil)
        try await fixture.enter("/shortcut reset-all", field: field, in: window)
        #expect(ShortcutAction.ordinaryManaged.allSatisfy { prefs[$0]?.chord == $0.defaultChord })
        #expect(!NativeSyntaxUI.identifiers(in: window).contains("syntax.shortcut.record.toggleOverlay"))
    }

    @Test func managedRecordSaveUsesOnlyTheCurrentCleanlyMountedEditor() async throws {
        let fixture = try Fixture(language: "en")
        defer { fixture.close() }
        let window = try await open(fixture)
        let closedField = try fixture.field(in: window, key: "library.command")
        try await fixture.enter("/shortcut set record-save --key K --modifiers command+shift", field: closedField, in: window)
        try await fixture.enter("/library create", field: closedField, in: window)
        let session = fixture.host.session
        await session.work?.value
        let workspace = try #require(session.workspace)
        let records = workspace.records, draft = records.creator
        workspace.navigation.selectedTab = .diary
        draft.title = "Shortcut save"
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Unsubmitted record text", before: nil), to: draft.document)
        try await SystemPageHost.settle(window)
        let body = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? NSTextView }.first {
            !$0.isFieldEditor && $0.isEditable && $0.string == "Unsubmitted record text"
        })
        try #require(window.makeFirstResponder(body))
        body.setMarkedText("组词", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: 0, length: 0))
        try #require(body.hasMarkedText())
        try await pressRecordSave(fixture, window: window)
        #expect(body.hasMarkedText() && records.creator === draft && records.items.isEmpty)
        body.unmarkText()
        workspace.navigation.selectedTab = .allItems
        try await SystemPageHost.settle(window)
        try await pressRecordSave(fixture, window: window)
        #expect(records.creator === draft && records.items.isEmpty)

        workspace.navigation.selectedTab = .diary
        try await SystemPageHost.settle(window)
        try await pressRecordSave(fixture, window: window)
        let result = try records.readTarget(.name("Shortcut save"))
        #expect(result.metadata.title == "Shortcut save" && records.creator !== draft)
        try await verifyExistingRecordSave(workspace, fixture: fixture, window: window)
        try await verifyUnknownRecordSave(workspace, fixture: fixture, window: window)
    }

    private func verifyExistingRecordSave(_ workspace: CoreWorkspaceSession, fixture: Fixture, window: NSWindow) async throws {
        let records = workspace.records
        let active = try #require(records.activeDraft)
        let before = active.baseline.metadata.reference
        active.title = "Revised shortcut record"
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Existing record update", before: nil), to: active.document)
        try #require(active.isDirty)
        try await SystemPageHost.settle(window)
        try await pressRecordSave(fixture, window: window)
        let persisted = try records.readTarget(.reference(before.object))
        #expect(persisted.metadata.reference.object == before.object && persisted.metadata.reference.revision != before.revision)
        #expect(persisted.metadata.title == "Revised shortcut record")
        #expect(persisted.document.blocks.contains { $0.content == .paragraph("Existing record update") })
        #expect(records.activeDraft === active && !active.isDirty)
        #expect(records.items.map(\.metadata.reference.object) == [before.object])
    }

    private func verifyUnknownRecordSave(_ workspace: CoreWorkspaceSession, fixture: Fixture, window: NSWindow) async throws {
        let store = try #require(workspace.tasks.port as? TemporaryTaskStore)
        let wrapper = CoreRecordAcknowledgementPort(store)
        defer { workspace.records.replacePort(store) }
        workspace.records.replacePort(wrapper)
        try #require(workspace.invokeRecord(.draftNew))
        let draft = workspace.records.creator
        let target = draft.document.baseline.owner.object
        draft.title = "Pending shortcut record"
        try await SystemPageHost.settle(window)
        wrapper.loseNextReply()
        try await pressRecordSave(fixture, window: window)
        #expect(wrapper.requests.count == 1 && workspace.records.pendingReferences == [target])
        try await pressRecordSave(fixture, window: window)
        #expect(wrapper.requests.count == 1 && workspace.records.pendingReferences == [target])
        #expect(workspace.records.resolve(target))
    }

    @Test func nativeApplicationMenuRebindsAndDisarmsExistingCommands() async throws {
        let fixture = try Fixture(language: "en")
        defer { fixture.close() }
        let window = try await open(fixture)
        let field = try fixture.field(in: window, key: "library.command")
        var terminationAttempts = 0, confirmations = 0
        let delegate = fixture.delegate
        delegate.terminationPolicy = .application
        delegate.presentQuitConfirmation = { _ in confirmations += 1; return .alertSecondButtonReturn }
        delegate.invokeTermination = { [weak delegate] in
            terminationAttempts += 1
            #expect(delegate?.applicationShouldTerminate(NSApp) == .terminateCancel)
        }
        try #require(delegate.mountOrdinaryApplicationMenu())
        defer { delegate.unmountOrdinaryApplicationMenu() }
        try await verifyMenuKeys(fixture, in: window, expected: [.workspace: "0", .settings: ",", .quit: "q"])
        try await verifyOlderSearchCommandZero(fixture, field: field, window: window)
        try await fixture.enter("/shortcut set settings --key J --modifiers command+shift", field: field, in: window)
        try await fixture.enter("/shortcut set quit --key K --modifiers command+shift", field: field, in: window)
        try await fixture.enter("/shortcut set workspace --key L --modifiers command+shift", field: field, in: window)
        try await verifyMenuKeys(fixture, in: window, expected: [.workspace: "l", .settings: "j", .quit: "k"])
        try #require(window.makeFirstResponder(nil))
        try await fixture.press(key: 0x26, text: "j", flags: [.command, .shift], in: window)
        #expect(fixture.host.session.navigation.selectedTab == .settings)
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: window)
        #expect(terminationAttempts == 1)
        try await verifyQuitDisarmAndRestore(fixture, window: window, attempts: { terminationAttempts })
        #expect(terminationAttempts == 2 && confirmations == 2 && fixture.host.window.isOpen)
        try await verifyWorkspaceEquivalent(fixture, original: window)
    }

    private func verifyOlderSearchCommandZero(_ fixture: Fixture, field: DaybookAppKitTextField, window: NSWindow) async throws {
        let prefs = fixture.preferences
        let suite = try #require(prefs.ordinaryWindowSuite), defaults = try #require(UserDefaults(suiteName: suite))
        let search = try #require(prefs.ordinarySearchShortcut)
        let raw = Data([1, 1, UInt8(ShortcutKey.zero), 1, 0])
        defaults.set(raw, forKey: OrdinarySearchShortcut.key)
        _ = search.capture()
        try await verifyMenuKeys(fixture, in: window, expected: [.workspace: ""])
        try #require(window.makeFirstResponder(nil))
        try await fixture.press(key: UInt16(ShortcutKey.zero), text: "0", flags: .command, in: window)
        _ = try fixture.editor(field, in: window)
        #expect(defaults.persistentDomain(forName: suite)?[OrdinarySearchShortcut.key] as? Data == raw)
        try await fixture.enter("/search shortcut reset", field: field, in: window)
        try await verifyMenuKeys(fixture, in: window, expected: [.workspace: "0"])
    }

    private func verifyQuitDisarmAndRestore(_ fixture: Fixture, window: NSWindow, attempts: () -> Int) async throws {
        let delegate = fixture.delegate
        let item = try #require(allItems(NSApp.mainMenu).first { $0.identifier == OrdinaryWorkspaceMenuItem.quit.nativeIdentifier })
        let field = try fixture.field(in: window, key: "library.command")
        let binding = try #require(fixture.preferences.ordinaryShortcuts?[.quit])
        let before = attempts()
        #expect(binding.apply(.disabled, from: binding.capture()) == .saved)
        delegate.quitFromOrdinaryMenu(item)
        #expect(attempts() == before)
        try await fixture.enter("/shortcut disable quit", field: field, in: window)
        try await verifyMenuKeys(fixture, in: window, expected: [.quit: ""])
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: window)
        try #require(!allItems(NSApp.mainMenu).contains {
            $0.keyEquivalent.lowercased() == "q" && $0.keyEquivalentModifierMask == .command
        })
        try await fixture.press(key: 0x0C, text: "q", flags: .command, in: window)
        #expect(attempts() == before)
        try await fixture.enter("/shortcut reset quit", field: field, in: window)
        try await verifyMenuKeys(fixture, in: window, expected: [.quit: "q"])
        let standard = allItems(NSApp.mainMenu).filter {
            $0.keyEquivalent.lowercased() == "q" && $0.keyEquivalentModifierMask == .command
        }
        try #require(standard == [item])
        try await fixture.press(key: 0x0C, text: "q", flags: .command, in: window)
        #expect(attempts() == before + 1)
        let original = NSApp.mainMenu
        let other = NSMenu()
        NSApp.mainMenu = other
        defer { NSApp.mainMenu = original }
        #expect(!delegate.mountOrdinaryApplicationMenu() && other.items.isEmpty)
        delegate.quitFromOrdinaryMenu(item)
        #expect(attempts() == before + 1)
    }

    private func verifyWorkspaceEquivalent(_ fixture: Fixture, original: NSWindow) async throws {
        let session = fixture.host.session
        original.performClose(nil)
        try #require(!fixture.host.window.isOpen)
        let auxiliary = NSWindow(contentRect: .init(x: 50, y: 50, width: 320, height: 220),
            styleMask: [.titled], backing: .buffered, defer: false)
        auxiliary.isReleasedWhenClosed = false
        defer { SystemPageHost.release(auxiliary) }
        auxiliary.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: auxiliary)
        try await fixture.press(key: 0x25, text: "l", flags: [.command, .shift], in: auxiliary)
        #expect(fixture.host.window.isOpen && fixture.host.session === session)
        #expect(session.navigation.selectedTab == .settings && session.workspace == nil)
    }

    private func open(_ fixture: Fixture) async throws -> WorkspacePanelWindow {
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow as? WorkspacePanelWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        return window
    }

    private func pressRecordSave(_ fixture: Fixture, window: NSWindow) async throws {
        try await fixture.press(key: 0x28, text: "k", flags: [.command, .shift], in: window)
    }

    private func clickRecorder(_ item: ShortcutAction, in window: NSWindow) async throws {
        let frame = try NativeSyntaxUI.frame("syntax.shortcut.record." + item.rawValue, in: window)
        try await SurfaceEventTestSupport.click(.init(x: frame.midX, y: frame.midY), in: window, delivery: "queue")
    }

    private func verifyMenuKeys(_ fixture: Fixture, in window: NSWindow, expected: [OrdinaryWorkspaceMenuItem: String]) async throws {
        for _ in 0..<12 {
            try await SystemPageHost.settle(window)
            let all = allItems(NSApp.mainMenu)
            if expected.allSatisfy({ role, key in
                let items = all.filter { $0.identifier == role.nativeIdentifier }
                return items.count == 1 && items.first?.keyEquivalent.lowercased() == key &&
                    items.first?.target === fixture.delegate && items.first?.title == role.title(in: fixture.delegate)
            }) { return }
            await Task.yield()
        }
        let actual = allItems(NSApp.mainMenu).map { $0.title + " " + $0.keyEquivalent }
        try #require(Bool(false), Comment(rawValue: "Ordinary native application menu bindings: \(actual)"))
    }

    private func allItems(_ menu: NSMenu?) -> [NSMenuItem] {
        menu?.items.flatMap { [$0] + allItems($0.submenu) } ?? []
    }
}

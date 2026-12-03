import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinarySearchGuideNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func opensTheRealGuideAndPrefillsWithoutRunningAcrossAMountedLibrary(language: String) async throws {
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(enhancedUI)
        NSApp.accessibilitySetValue(true, forAttribute: enhancedUI)
        defer { NSApp.accessibilitySetValue(previous ?? false, forAttribute: enhancedUI) }
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: language); defer { fixture.close() }
        let window = try await show(fixture, minimum: language != "en")
        let session = fixture.host.session, locale = fixture.preferences.resolvedLocale
        let field = try fixture.field(in: window, key: "library.command")
        try await fixture.enter("/", field: field, in: window)
        #expect(session.commandBuffer.commandHelp != nil && session.workspace == nil)
        if language == "en" {
            try await openFromHelp(in: window)
        } else {
            try await fixture.press(key: 53, text: "\u{1b}", flags: [], in: window)
            #expect(session.commandBuffer.commandHelp == nil && field.currentEditor() === window.firstResponder)
            try await click("workspace.sidebar.tab.searchGuide", in: window)
        }
        #expect(session.commandBuffer.commandHelp == nil)
        #expect(session.navigation.selectedTab == .searchGuide)
        try await waitFor("searchGuide.page", in: window)
        let closed = CoreCommandCatalog.entries(registry: session.registry, locale: locale, input: "")
        #expect(closed.contains { $0.id == "library.create" } && !closed.contains { $0.id == "task.create" })
        let creation = try #require(closed.first { $0.id == "library.create" })
        try await revealCategory(.settings, in: window)
        try await click("searchGuide.command.library.create", in: window)
        #expect(session.commandBuffer.text == creation.prefix + " " && session.workspace == nil && session.work == nil)
        #expect(try fixture.libraryContents() == fixture.originalContents)
        let stale = try #require(session.commandDiscovery.prefill(creation, from: .guide))

        try await fixture.enter("/library create", field: field, in: window)
        await session.work?.value
        try await SystemPageHost.settle(window)
        let workspace = try #require(session.workspace), tasks = workspace.tasks
        #expect(!stale())
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/task create GuideNeedle --body Original", in: session))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/task open GuideNeedle", in: session))
        let draft = try #require(tasks.activeSharedDraft)
        let original = draft.title
        draft.title = "Unsaved draft"; defer { draft.title = original }
        let current = try fixture.field(in: window, key: "content.search.currentList")
        let title = L10n.string("tab.searchGuide", locale: locale)
        let command = (language == "en" ? "/tab " : "/去页面 ") + "\"\(title)\""
        try await fixture.enter(command, field: current, in: window)
        try await waitFor("searchGuide.page", in: window)
        #expect(session.navigation.selectedTab == .searchGuide && tasks.commandDraft.isEmpty)
        let entries = CoreCommandCatalog.entries(registry: session.registry, locale: locale, input: "")
        let row = try #require(entries.first { $0.id == "task.create" })
        #expect(!entries.contains { $0.id == "library.create" })
        try await revealCategory(.task, in: window)
        try await click("searchGuide.command.task.create", in: window)
        #expect(tasks.commandDraft == row.prefix + " " && tasks.activeSharedDraft === draft && draft.title == "Unsaved draft")
        try await searchAndReturn(fixture, field: current, in: window)
        #expect(tasks.activeSharedDraft === draft && draft.title == "Unsaved draft")
    }

    @Test func oldEntriesInputGenerationsAndOtherWindowCannotPrefill() async throws {
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: "en"); defer { fixture.close() }
        let window = try await show(fixture, minimum: false), session = fixture.host.session
        let field = try fixture.field(in: window, key: "library.command")
        try await fixture.enter("/tab searchGuide", field: field, in: window)
        let entry = try #require(CoreCommandCatalog.entries(registry: session.registry, locale: .init(identifier: "en"), input: "")
            .first { $0.id == "library.create" })
        let later = try #require(session.commandDiscovery.prefill(entry, from: .guide))
        let earlierText = session.commandBuffer.text
        session.commandBuffer.text = earlierText
        #expect(!later() && session.commandBuffer.text.isEmpty)

        try #require(window.makeFirstResponder(field))
        let editor = try fixture.editor(field, in: window)
        editor.setMarkedText("拼音", selectedRange: .init(location: 2, length: 0), replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        let composing = try #require(session.commandDiscovery.prefill(entry, from: .guide))
        #expect(!composing() && editor.hasMarkedText())
        session.commandBuffer.presentCommandHelp()
        let help = try #require(session.commandBuffer.commandHelp)
        let escape = try PickerNativeTestSupport.key(code: 53, chars: "\u{1b}", in: window)
        let focus = try fixture.action()
        #expect(!focus.dismissCommandHelp(escape) && session.commandBuffer.commandHelp == help)
        session.commandBuffer.closeCommandHelp(help)
        editor.setMarkedText("", selectedRange: .init(location: 0, length: 0), replacementRange: editor.markedRange())
        session.commandBuffer.text = ""

        let old = try #require(session.commandDiscovery.prefill(entry, from: .guide))
        session.registry.unregister(.init(entry.id))
        let replacement = OrdinaryLibraryAction(.create, workspace: session)
        #expect(replacement.registration == entry.registration)
        session.registry.register(replacement)
        #expect(!old() && session.commandBuffer.text.isEmpty)

        let current = try #require(CoreCommandCatalog.entries(registry: session.registry, locale: .init(identifier: "en"), input: "")
            .first { $0.id == "library.create" })
        let lostKey = try #require(session.commandDiscovery.prefill(current, from: .guide))
        let other = try CoreSearchFocusNativeTests.FocusFixture(language: "en"); defer { other.close() }
        let otherWindow = try await show(other, minimum: false)
        #expect(otherWindow.isKeyWindow && !window.isKeyWindow && window.isVisible)
        #expect(!lostKey() && session.commandBuffer.text.isEmpty && other.host.session.commandBuffer.text.isEmpty)
    }

    private func searchAndReturn(_ fixture: CoreSearchFocusNativeTests.FocusFixture,
                                 field: DaybookAppKitTextField, in window: NSWindow) async throws {
        let session = fixture.host.session
        try await fixture.enter("GuideNeedle", field: field, in: window)
        try await waitFor("content.search.results", in: window)
        try await waitFor("content.search.hit", in: window)
        #expect(!NativeSyntaxUI.identifiers(in: window).contains("searchGuide.page"))
        try await click("content.search.hit", in: window)
        try await waitFor("content.object.preview", in: window)
        try await fixture.enter("/content close", field: field, in: window)
        try await waitFor("content.search.results", in: window)
        #expect(session.navigation.selectedTab == .searchGuide && session.commandBuffer.text == "GuideNeedle")
        try #require(window.makeFirstResponder(field))
        let editor = try fixture.editor(field, in: window)
        editor.insertText("", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await waitFor("searchGuide.page", in: window)
        #expect(session.commandBuffer.text.isEmpty)
    }

    private func revealCategory(_ category: ActionCategory, in window: NSWindow) async throws {
        try await click("searchGuide.catalog." + category.rawValue, in: window)
    }

    private func node(_ id: String, in window: NSWindow) throws -> NSObject {
        try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        }, "Missing \(id) in the current window")
    }

    private func click(_ id: String, in window: NSWindow) async throws {
        let target = try node(id, in: window)
        try await SettingsButtonTestSupport.reveal(target, in: window)
        try await SettingsButtonTestSupport.click(target, in: window)
    }

    private func openFromHelp(in window: NSWindow) async throws {
        let item = try #require(([window] + (window.childWindows ?? [])).compactMap { owner in
            SettingsButtonTestSupport.buttons(in: owner).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "searchGuide.open"
            }.map { (node: $0, owner: owner) }
        }.first)
        if item.owner.isKeyWindow {
            try await SettingsButtonTestSupport.click(item.node, in: item.owner)
        } else {
            let press = NSSelectorFromString("accessibilityPerformPress")
            try #require(item.node.responds(to: press))
            _ = item.node.perform(press)
            try await SystemPageHost.settle(window)
        }
    }

    private func waitFor(_ id: String, in window: NSWindow) async throws {
        for _ in 0..<24 {
            try await SystemPageHost.settle(window)
            if NativeSyntaxUI.identifiers(in: window).contains(id) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(NativeSyntaxUI.identifiers(in: window).contains(id), "Missing \(id)")
    }

    private func show(_ fixture: CoreSearchFocusNativeTests.FocusFixture, minimum: Bool) async throws -> NSWindow {
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow)
        if minimum { window.setContentSize(DaybookMetrics.Window.workspaceMinSize) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        return window
    }
}

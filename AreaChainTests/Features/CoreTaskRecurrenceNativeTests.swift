import AppKit
import ApplicationCore
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskRecurrenceNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func originalTaskPageCompletesExactlyOneSelectedOccurrence(language: String) async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try delegate.installOrdinaryWorkspaceCandidate(slot: f.slot, preferences: prefs, registry: registry)
        let activation = NSApp.activationPolicy()
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousAccessibility = NSApp.accessibilityAttributeValue(enhanced)
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer {
            NSApp.accessibilitySetValue(previousAccessibility ?? false, forAttribute: enhanced)
            host.session.commandBuffer.text = ""
            _ = host.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(activation)
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: host.session))
        await host.session.work?.value
        let workspace = try #require(host.session.workspace)
        let create = language == "en" ? "/task create" : "/事项 新建"
        let rule = " --repeat weekly --repeat-weekdays mon,wed,fri --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try await enter(create + " Native --body Needle" + rule, in: window, locale: prefs.resolvedLocale)
        try await editSharedContent(in: workspace, window: window, locale: prefs.resolvedLocale)
        let list = language == "en" ? "/task list" : "/事项 列表"
        try await enter(list + " --plan-from 2026-03-02 --plan-through 2026-03-06 --zone UTC", in: window, locale: prefs.resolvedLocale)
        try await SystemPageHost.settle(window)
        let range = try #require(workspace.tasks.recurrence.range)
        try #require(range.items.count == 3)
        let button = try await completeButton(in: window, locale: prefs.resolvedLocale)
        try await SettingsButtonTestSupport.reveal(button, in: window)
        try await SettingsButtonTestSupport.click(button, in: window)
        try await SystemPageHost.settle(window)
        let updated = try #require(workspace.tasks.recurrence.range)
        #expect(Set(range.items.map(\.reference)) == Set(updated.items.map(\.reference)))
        #expect(updated.items.filter {
            if case .recorded(let task) = $0 { return task.occurrence.state == .completed && task.occurrence.facts.count == 1 }
            return false
        }.count == 1)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func editSharedContent(in workspace: CoreWorkspaceSession, window: NSWindow, locale: Locale) async throws {
        let search = try #require(workspace.search)
        try await enter("/search query Needle", in: window, locale: locale)
        await search.pendingOperation?.value
        let object = try #require(search.items.first?.object.object)
        try await enter("/search open id:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString)", in: window, locale: locale)
        await search.pendingOperation?.value
        try await SystemPageHost.settle(window)
        let preview = try #require(workspace.preview,
            "Expected opened search preview, phase: \(search.phase), feedback: \(workspace.tasks.messageKey)")
        try #require(preview.definition?.object == object)
        let title = L10n.string("core.task.definition.edit", locale: locale)
        let edit = try #require(SettingsButtonTestSupport.buttons(in: window).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.task.definition.edit"
                || SettingsButtonTestSupport.value($0, "accessibilityLabel") as? String == title
                || SettingsButtonTestSupport.value($0, "accessibilityTitle") as? String == title
        })
        try await SettingsButtonTestSupport.reveal(edit, in: window)
        try await SettingsButtonTestSupport.click(edit, in: window)
        try await SystemPageHost.settle(window)
        let draft = try #require(workspace.tasks.activeSharedDraft)
        #expect(workspace.tasks.activeEditDraft == nil && draft.object == object)
        let input = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }
            .first { $0.stringValue == "Native" })
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("Edited shared", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
        let saved = try workspace.tasks.definitions.read(.definition(object), library: workspace.library)
        #expect(saved.definition.title == "Edited shared" && !draft.isDirty)
    }

    private func completeButton(in window: NSWindow, locale: Locale) async throws -> NSObject {
        let translated = L10n.string("core.task.complete", locale: locale)
        func visible() -> NSObject? {
            SettingsButtonTestSupport.buttons(in: window).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.task.recurrence.complete"
                    || SettingsButtonTestSupport.value($0, "accessibilityLabel") as? String == translated
                    || SettingsButtonTestSupport.value($0, "accessibilityTitle") as? String == translated
            }
        }
        if visible() == nil {
            for scroll in SettingsButtonTestSupport.elements(window.contentView).compactMap({ $0 as? NSScrollView }) {
                let frame = scroll.convert(scroll.bounds, to: nil)
                guard frame.width > WorkspaceLayout.sidebarWidth, let document = scroll.documentView else { continue }
                let y = document.isFlipped ? max(document.bounds.minY, document.bounds.maxY - scroll.contentView.bounds.height) : document.bounds.minY
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await SystemPageHost.settle(window)
        }
        return try #require(visible(), "The repeating occurrence must expose its native completion button")
    }

    private func enter(_ command: String, in window: NSWindow, locale: Locale) async throws {
        try await SystemPageHost.settle(window)
        let input = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: locale)
        })
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(command, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
    }
}

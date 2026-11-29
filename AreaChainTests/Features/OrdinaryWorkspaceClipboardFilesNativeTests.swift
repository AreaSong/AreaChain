import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceClipboardFilesNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func filesOnlyCandidateUsesTheOriginalClipboardAndCollectionPages(language: String) async throws {
        let f = try OrdinaryClipboardFilesFixture(), delegate = AppDelegate()
        let preferences = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OrdinaryFilesNative." + UUID().uuidString)))
        preferences.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try delegate.installOrdinaryWorkspaceCandidate(slot: f.disk.slot, preferences: preferences, registry: registry,
            clipboardFilesSource: f.source)
        let activation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(activation)
            f.close()
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let workspace = try await f.open(host.session, create: true)
        let files = try #require(workspace.clipboard?.files)
        workspace.navigation.selectedTab = .clipboard
        try await SystemPageHost.settle(window)
        let ids = NativeSyntaxUI.identifiers(in: window)
        #expect(ids.contains("clipboard.files.panel") && ids.contains("clipboard.sample-files"))
        #expect(!ids.contains("clipboard.sample-text") && !ids.contains("clipboard.original.controls"))
        #expect(!ids.contains("clipboard.observe") && workspace.registry.action(for: "clipboard.observe-text") == nil)
        try await click("clipboard.sample-files", in: window); await files.work?.value
        let observation = try #require(files.observations.first)
        #expect(observation.input.members.map(\.resource.content.filename) == ["First 中文.txt", "Empty.bin", "Same bytes.txt"])

        try await enterCollectionName("Native files / 合成文件", in: window, locale: preferences.resolvedLocale)
        #expect(files.collectionDraft(observation.input.observation).title == "Native files / 合成文件")
        try await click("clipboard.import-and-collect", in: window); await files.work?.value
        let collection = try #require(files.rows.first?.collection?.current)
        #expect(collection.title == "Native files / 合成文件" && collection.members.count == 3)
        try await click("clipboard.file-open-collection", in: window); await workspace.collections?.work?.value
        try await SystemPageHost.settle(window)
        #expect(workspace.navigation.selectedTab == .collections && workspace.collections?.editing == collection.reference.object)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("collections.page"))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func enterCollectionName(_ title: String, in window: NSWindow, locale: Locale) async throws {
        try await SystemPageHost.settle(window)
        let field = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == L10n.string("clipboard.files.collectionTitle", locale: locale)
        })
        try await SettingsButtonTestSupport.reveal(field, in: window)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(title, replacementRange: .init(location: 0, length: editor.string.utf16.count))
    }

    private func click(_ id: String, in window: NSWindow) async throws {
        try await SystemPageHost.settle(window)
        let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        })
        try await SettingsButtonTestSupport.reveal(node, in: window)
        try await SettingsButtonTestSupport.click(node, in: window)
    }
}

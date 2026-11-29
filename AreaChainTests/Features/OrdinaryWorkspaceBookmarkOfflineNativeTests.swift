import AppKit
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceBookmarkOfflineNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeFixtureFetchBodySearchAndFixedImageUseTheOriginalWorkbench(language: String) async throws {
        let f = try OrdinaryBookmarkWorkspaceFixture(), delegate = AppDelegate()
        let defaults = try #require(UserDefaults(suiteName: "AreaChain.OrdinaryBookmarkNative." + UUID().uuidString))
        let prefs = AppPreferences(defaults: defaults)
        prefs.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try f.candidate(source: .init(), preferences: prefs, registry: registry, delegate: delegate)
        let originalActivation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.session.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(originalActivation)
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let workspace = try await f.open(host, create: true)
        try f.create(in: workspace)
        let archive = try f.archive(workspace)
        try await press("bookmark.fetch", in: window, locale: prefs.resolvedLocale)
        await archive.work?.value
        let captured = try #require(archive.versions.first)
        #expect(captured.isPartial && captured.images.count == 2)
        try await f.verifySearch(captured, in: workspace)
        try await verifyImage(f, captured: captured, workspace: workspace, window: window, locale: prefs.resolvedLocale)
        #expect(host.window.hostedWindow === window)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func verifyImage(
        _ fixture: OrdinaryBookmarkWorkspaceFixture, captured: BookmarkOfflineSnapshot,
        workspace: CoreWorkspaceSession, window: NSWindow, locale: Locale
    ) async throws {
        for _ in 0..<30 where !NativeSyntaxUI.identifiers(in: window).contains("bookmarks.offline.openImage") {
            try await SystemPageHost.settle(window)
        }
        let ids = NativeSyntaxUI.identifiers(in: window)
        #expect(ids.contains("bookmarks.offline.reader") && ids.contains("bookmarks.offline.omittedImage"))
        #expect(ids.contains("bookmarks.offline.fixedImage"))
        try await press("bookmarks.offline.openImage", in: window, locale: locale)
        await workspace.resourcePreviewWork?.value
        let fixed = try fixture.image(in: captured)
        #expect(workspace.resourcePreview?.read?.content.reference == fixed)
    }

    private func press(_ id: String, in window: NSWindow, locale: Locale) async throws {
        try await SystemPageHost.settle(window)
        let button = try SettingsButtonTestSupport.button(id, locale: locale.identifier, in: window)
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(button.responds(to: press))
        _ = button.perform(press)
        try await SystemPageHost.settle(window)
    }
}

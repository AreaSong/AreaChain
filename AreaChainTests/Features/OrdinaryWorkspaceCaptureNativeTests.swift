import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceCaptureNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func originalCapturePageSavesAndOpensThePublishedFixedVersion(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try delegate.installOrdinaryWorkspaceCandidate(slot: fixture.slot, preferences: prefs, registry: registry, captureSource: .init())
        let activation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(activation)
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let workspace = try await OrdinaryWorkspaceCaptureTests.open(host.session, create: true)
        let capture = try #require(workspace.capture), resources = try #require(workspace.resources)
        workspace.navigation.revealTab(.attachments)
        try await SystemPageHost.settle(window)
        await capture.work?.value
        let ids = NativeSyntaxUI.identifiers(in: window)
        #expect(ids.contains("capture.panel") && !ids.contains("capture.platform.sources"))
        #expect(workspace.registry.action(for: "capture.own-window") == nil)
        #expect(window.isKeyWindow)
        let source = language == "en" ? "/capture window 500" : "/截图 区域 --rect -800,-100,1620,450"
        try await enter(source, in: window, locale: prefs.resolvedLocale)
        await capture.work?.value
        try #require(capture.session.current?.request.origin == .synthetic)
        #expect(resources.items.isEmpty)

        let name = try await saveThroughCaptureField(capture, in: window)
        await workspace.resourcePreviewWork?.value
        let original = try resources.readTarget(.name(name))
        let preview = try #require(workspace.resourcePreview)
        #expect(preview.reference == .fixed(original.content.reference) && preview.read?.bytes?.isEmpty == false)
        #expect(original.content.capture?.mode == (language == "en" ? .window : .region))
        workspace.dismissPreview()
        let reference = original.content.reference
        let open = language == "en" ? "/resource open" : "/资源 打开"
        let command = "\(open) id:\(reference.object.library.rawValue)/\(reference.object.object.rawValue)"
            + " --version \(reference.contentRevision.rawValue)"
        try await enter(command, in: window, locale: prefs.resolvedLocale)
        await workspace.resourcePreviewWork?.value
        #expect(workspace.resourcePreview?.reference == .fixed(reference) && workspace.tasks.commandDraft.isEmpty)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func saveThroughCaptureField(_ capture: CoreCaptureWorkspace, in window: NSWindow) async throws -> String {
        capture.name = "Synthetic screenshot"
        try await SystemPageHost.settle(window)
        let field = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }
            .first { $0.stringValue == "Synthetic screenshot" })
        try await SettingsButtonTestSupport.reveal(field, in: window)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(" / 合成截图", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        let name = "Synthetic screenshot / 合成截图"
        #expect(capture.name == name)
        try await SettingsButtonTestSupport.key(36, in: window)
        await capture.work?.value
        #expect(capture.messageKey == "capture.saved")
        return name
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

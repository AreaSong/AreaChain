import AppKit
import ApplicationCore
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreResourceLifecycleNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func resourceReturnsThroughTheSamePageAndReadOnlyViewer(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), session = fixture.makeSession()
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: language == "en" ? .light : .dark,
            locale: language, size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        func submit(_ command: String) -> Bool { OrdinaryLibraryWorkspaceFixture.submit(command, in: session) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        _ = submit("/library create"); await session.work?.value
        let workspace = try #require(session.workspace), resources = try #require(workspace.resources)
        let file = try fixture.resourceFile()
        _ = submit("/resource import --source \"\(file.path)\" --name \"Resource fixture\"")
        await workspace.resourceWork?.value
        let original = try #require(resources.items.first)
        workspace.navigation.selectedTab = .attachments
        try await press("resources.active.recycle", in: window, language: language)
        await workspace.resourceWork?.value
        #expect(resources.items.isEmpty)
        try await press("resources.mode.recycled", in: window, language: language)
        #expect(resources.recycledItems.first?.content == original.content)
        try await press("resources.recycled.inspect", in: window, language: language)
        await workspace.resourcePreviewWork?.value
        let preview = try #require(workspace.resourcePreview)
        #expect(preview.inspection != nil && preview.read?.bytes == fixture.resourceBytes)
        try await SystemPageHost.settle(window)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("resources.recycled.preview"))
        try await press("content.preview.close", in: window, language: language)
        try await press("resources.recycled.restore", in: window, language: language)
        await workspace.resourceWork?.value
        try await press("resources.mode.active", in: window, language: language)
        #expect(resources.items.first?.content == original.content)
        try #require(submit("/library close"))
    }

    private func press(_ id: String, in window: NSWindow, language: String) async throws {
        try await SystemPageHost.settle(window)
        let button = try SettingsButtonTestSupport.button(id, locale: language, in: window)
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(button.responds(to: press))
        _ = button.perform(press)
        try await SystemPageHost.settle(window)
    }
}

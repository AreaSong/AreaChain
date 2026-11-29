import AppKit
import ApplicationCore
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreRecordLifecycleNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func lifecycleUsesTheOriginalRecordPageAndRestoresTheSameDocument(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), session = fixture.makeSession(withSource: false)
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: language == "en" ? .light : .dark, locale: language,
            size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        let open = language == "en" ? "/library create" : "/资料库 创建"
        _ = OrdinaryLibraryWorkspaceFixture.submit(open, in: session)
        await session.work?.value
        let workspace = try #require(session.workspace)
        workspace.navigation.selectedTab = .diary
        let create = language == "en" ? "/record create \"Original body\" --title \"Visible record\"" :
            "/记录 创建 \"Original body\" --title \"Visible record\""
        try #require(OrdinaryLibraryWorkspaceFixture.submit(create, in: session))
        let original = try #require(workspace.records.items.first)
        let object = original.metadata.reference.object
        try await press("records.active.recycle", in: window, language: language)
        #expect(workspace.records.items.isEmpty)
        try await press("records.mode.recycled", in: window, language: language)
        #expect(workspace.records.recycling.items.map(\.metadata.reference.object) == [object])
        try await press("records.recycled.inspect", in: window, language: language)
        let preview = try #require(workspace.preview)
        #expect(preview.isRecycledRecord && preview.document.document == original.document)
        try await press("content.preview.close", in: window, language: language)
        #expect(workspace.preview == nil)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library open", in: session)
        await session.work?.value
        let reopened = try #require(session.workspace)
        reopened.navigation.selectedTab = .diary
        try await press("records.mode.recycled", in: window, language: language)
        try await press("records.recycled.restore", in: window, language: language)
        #expect(reopened.records.recycling.items.isEmpty)
        try await press("records.mode.active", in: window, language: language)
        let restored = try #require(reopened.records.items.first)
        #expect(restored.metadata.reference.object == object && restored.document == original.document)
        #expect(restored.metadata.reference != original.metadata.reference)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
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

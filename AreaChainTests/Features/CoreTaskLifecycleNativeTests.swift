import AppKit
import ApplicationCore
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskLifecycleNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func taskUsesOriginalEditorAndReadOnlyViewerBeforeRestoration(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), session = fixture.makeSession(withSource: false)
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: language == "en" ? .light : .dark, locale: language,
            size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session)
        await session.work?.value
        let workspace = try #require(session.workspace)
        workspace.navigation.selectedTab = .allItems
        let create = language == "en" ? "/task create \"Visible task\" --body \"Original body\"" :
            "/事项 新建 \"Visible task\" --body \"Original body\""
        try #require(OrdinaryLibraryWorkspaceFixture.submit(create, in: session))
        let task = try #require(workspace.tasks.items.first)
        let object = task.definition.reference.object
        try await press("core.task.edit", in: window, language: language)
        #expect(workspace.tasks.activeEditDraft?.baseline == task)
        try await press("core.task.recycle", in: window, language: language)
        #expect(workspace.tasks.items.isEmpty)
        try await press("core.task.scope.recycled", in: window, language: language)
        #expect(workspace.tasks.recycling.items.map(\.definition.reference.object) == [object])
        try await press("core.task.inspect-recycled", in: window, language: language)
        let preview = try #require(workspace.preview)
        #expect(preview.isRecycledTask && preview.definition == nil && preview.document.document == task.document)
        try await press("content.preview.close", in: window, language: language)
        #expect(workspace.preview == nil)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library open", in: session)
        await session.work?.value
        let reopened = try #require(session.workspace)
        reopened.navigation.selectedTab = .allItems
        try await press("core.task.scope.recycled", in: window, language: language)
        try await press("core.task.restore", in: window, language: language)
        #expect(reopened.tasks.recycling.items.isEmpty)
        try await press("core.task.scope.active", in: window, language: language)
        let current = try #require(reopened.tasks.items.first)
        #expect(current.definition.reference.object == object && current.document == task.document)
        #expect(current.occurrence == task.occurrence && current.definition.reference != task.definition.reference)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
    }

    private func press(_ id: String, in window: NSWindow, language: String) async throws {
        try await SystemPageHost.settle(window)
        let button: NSObject
        if id == "content.preview.close" {
            button = try SettingsButtonTestSupport.button(id, locale: language, in: window)
        } else {
            button = try #require(SettingsButtonTestSupport.buttons(in: window).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
            })
        }
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(button.responds(to: press))
        _ = button.perform(press)
        try await SystemPageHost.settle(window)
    }
}

import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct IsolatedCoreWorkspaceNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func attachedCorePagesDriveSidebarAndProgrammaticRouting(language: String) async throws {
        let fixture = try CoreSearchFixture(); defer { fixture.close() }
        let compact = language == "zh-Hans"
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: compact ? .dark : .light,
            size: compact ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, workspace: fixture.workspace)
        defer { host.close() }
        let navigation = fixture.workspace.navigation
        try await SystemPageHost.settle(host.window)
        let initial = NativeSyntaxUI.identifiers(in: host.window)
        #expect(Set(initial.filter { $0.hasPrefix("workspace.sidebar.tab.") }) ==
            ["workspace.sidebar.tab.allItems", "workspace.sidebar.tab.diary", "workspace.sidebar.tab.tags",
             "workspace.sidebar.tab.bookmarks", "workspace.sidebar.tab.trash"])
        #expect(initial.contains("core.tasks.feedback"))
        #expect(!initial.contains("workspace.header.inspector.toggle"))
        navigation.selectedTab = .diary
        try await SystemPageHost.settle(host.window)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("records.feedback"))

        let unavailable = L10n.string("unified.page.unavailable", locale: host.locale)
        for tab in [WorkspaceTab.privacy, .dataBackup, .attachments, .clipboard, .collections, .settings, .gantt] {
            navigation.selectedTab = tab
            try await SystemPageHost.settle(host.window)
            #expect(try host.strings(identifier: "workspace.core.page.unavailable").contains(unavailable))
            let ids = NativeSyntaxUI.identifiers(in: host.window)
            #expect(ids.isDisjoint(with: ["privacy.unlock.settings", "data.backup.page", "core.tasks.feedback", "records.feedback"]))
        }
        navigation.selectedTab = .allItems
        try await SystemPageHost.settle(host.window)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("core.tasks.feedback"))
    }

    @Test func isolatedHostWithoutAnyCorePortsKeepsOldPagesAndSidebarUnmounted() async throws {
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        navigation.selectedTab = .allItems
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.CoreRouting." + UUID().uuidString)))
        let window = SystemPageHost.window(MainSplitWorkspaceView(isolatedCore: navigation),
            container: try AppStartup.memoryContainer(), scheme: .light, locale: "en",
            size: DaybookMetrics.Window.workspaceMinSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        for tab in [WorkspaceTab.allItems, .diary, .privacy, .dataBackup, .gantt] {
            navigation.selectedTab = tab
            try await SystemPageHost.settle(window)
            let ids = NativeSyntaxUI.identifiers(in: window)
            #expect(ids.contains("workspace.core.page.unavailable"))
            #expect(ids.contains("workspace.header.search.unavailable"))
            #expect(!ids.contains { $0.hasPrefix("workspace.sidebar.tab.") })
            #expect(ids.isDisjoint(with: ["privacy.unlock.settings", "data.backup.page", "workspace.header.inspector.toggle"]))
        }
    }
}

import ApplicationCore
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CorePageHelpWorkspaceTests {
    @Test func registeredHelpUsesActualPageAndPreservesTheDraftAndLaterInput() throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        try #require(fixture.command("/task create Retained"))
        try #require(fixture.command("/task open Retained"))
        let draft = try #require(tasks.activeSharedDraft)
        draft.title = "Unsaved title"
        workspace.navigation.selectedTab = .gantt
        let source = try #require(workspace.pageHelpSource)
        let action = try #require(workspace.registry.action(for: CorePageHelpAction.actionID) as? CorePageHelpAction)
        #expect(source.key == "core.gantt.help" && !action.recordsUndo && action.permissionLevel == .normal)
        #expect(CoreCommandCatalog.entries(registry: workspace.registry, locale: Locale(identifier: "en"), input: "/help p")
            .contains { $0.id == "help.page" })
        tasks.commandDraft = "/help page"
        #expect(workspace.navigation.pageHelp.presentation(for: source) == nil)
        let submitted = tasks.commandBuffer.capture(tasks.commandDraft)
        tasks.commandDraft = "/record create Later"
        #expect(!action.invoke(true, from: source, command: submitted).success)
        #expect(tasks.commandDraft == "/record create Later" && workspace.navigation.pageHelp.presentation(for: source) == nil)
        try #require(fixture.command("/help page"))
        #expect(tasks.commandDraft.isEmpty && workspace.navigation.pageHelp.presentation(for: source) != nil)
        try #require(fixture.command("/帮助 页面 关闭"))
        #expect(tasks.commandDraft.isEmpty && workspace.navigation.pageHelp.presentation(for: source) == nil)
        try #require(fixture.command("/当前页面说明 显示"))
        try #require(fixture.command("/help page toggle"))
        #expect(workspace.navigation.pageHelp.presentation(for: source) == nil)
        #expect(draft.title == "Unsaved title" && draft.isDirty)
        #expect(try tasks.readTarget(.name("Retained")).definition.title == "Retained")
    }

    @Test func obsoletePageCoverWindowAndPopoverCallbacksCannotReopenOrCloseHelp() throws {
        let fixture = try CoreCalendarFixture(), second = try CoreCalendarFixture()
        defer { fixture.close(); second.close() }
        let workspace = fixture.workspace, other = second.workspace, navigation = workspace.navigation
        navigation.selectedTab = .gantt
        other.navigation.selectedTab = .gantt
        let action = try #require(workspace.registry.action(for: CorePageHelpAction.actionID) as? CorePageHelpAction)
        let otherAction = try #require(other.registry.action(for: CorePageHelpAction.actionID) as? CorePageHelpAction)
        let old = try #require(workspace.pageHelpSource)
        try #require(action.invoke(true, from: old).success)
        let oldPresentation = try #require(navigation.pageHelp.presentation(for: old))
        try #require(action.invoke(false, from: old, presentation: oldPresentation).success)
        try #require(action.invoke(true, from: old).success)
        #expect(!action.invoke(false, from: old, presentation: oldPresentation).success)
        #expect(navigation.pageHelp.presentation(for: old) != nil)

        #expect(!otherAction.invoke(true, from: old).success)
        navigation.selectedTab = .diary
        navigation.selectedTab = .gantt
        #expect(!action.invoke(true, from: old).success)
        let beforeTag = try #require(workspace.pageHelpSource)
        navigation.selectedTagID = UUID()
        #expect(workspace.pageHelpSource == nil && !fixture.command("/help page"))
        #expect(workspace.tasks.commandDraft == "/help page")
        navigation.selectedTagID = nil
        #expect(!action.invoke(true, from: beforeTag).success)

        try #require(fixture.command("/record create body --title Preview"))
        let record = try workspace.records.readTarget(.name("Preview"))
        navigation.selectedTab = .diary
        let beforeCover = try #require(workspace.pageHelpSource)
        try #require(action.invoke(true, from: beforeCover).success)
        try #require(workspace.open(.current(record.metadata.reference.object), position: .object))
        #expect(navigation.selectedTab == .diary && workspace.pageHelpSource == nil)
        #expect(!fixture.command("/help page"))
        try #require(fixture.command("/help page close"))
        workspace.dismissPreview()
        #expect(navigation.selectedTab == .diary)
        #expect(!action.invoke(true, from: beforeCover).success)
        let beforePort = try #require(workspace.pageHelpSource)
        workspace.replaceObjectPort(fixture.task.store)
        #expect(!action.invoke(true, from: beforePort).success)
        let mounting = UUID(), replacement = UUID()
        navigation.pageHelp.mount(mounting)
        let previousWindow = try #require(workspace.pageHelpSource)
        try #require(action.invoke(true, from: previousWindow).success)
        navigation.pageHelp.unmount(mounting)
        navigation.pageHelp.mount(replacement)
        #expect(!action.invoke(true, from: previousWindow).success)
        let newWindow = try #require(workspace.pageHelpSource)
        try #require(action.invoke(true, from: newWindow).success)
        navigation.pageHelp.unmount(mounting)
        #expect(navigation.pageHelp.presentation(for: newWindow) != nil)
        workspace.retireDocumentAccess()
        #expect(!action.invoke(true).success)
    }

    @Test func filteredSearchCoverIsNeverHelpAndCommandAckDoesNotReopenIt() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace
        workspace.navigation.selectedTab = .gantt
        let action = try #require(workspace.registry.action(for: CorePageHelpAction.actionID) as? CorePageHelpAction)
        let search = try #require(workspace.search)
        let beforeSearch = try #require(workspace.pageHelpSource)
        try #require(action.invoke(true, from: beforeSearch).success)
        let query = ContentSearchQuery(library: workspace.library, text: "", types: [.record])
        await search.search(query, immediately: true)?.value
        #expect(search.isPresented && workspace.pageHelpSource == nil && !action.invoke(true, from: beforeSearch).success)
        workspace.tasks.commandDraft = "/help page"
        #expect(!search.isPresented)
        let returned = try #require(workspace.pageHelpSource)
        #expect(returned != beforeSearch && workspace.navigation.pageHelp.presentation(for: returned) == nil)
        try #require(workspace.tasks.submitCommand())
        #expect(workspace.tasks.commandDraft.isEmpty && !search.isPresented && search.query == query)
        #expect(workspace.navigation.pageHelp.presentation(for: returned) != nil)
        workspace.navigation.selectedTab = .attachments
        #expect(workspace.pageHelpSource == nil && !fixture.command("/help page"))
        try #require(fixture.command("/help page close"))
    }

    @Test func legacyAndCorePageDescriptionsMatchEachHost() throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let navigation = fixture.workspace.navigation
        navigation.selectedTab = .diary
        #expect(navigation.legacyPageHelpSource?.key == "diary.page.subtitle")
        #expect(fixture.workspace.pageHelpSource?.key == "core.records.page.help")
        navigation.selectedTab = .quadrant
        #expect(navigation.legacyPageHelpSource?.key == "quadrant.hint")
        #expect(WorkspaceTab.quadrant.helpKeyName(forCore: true) == "core.quadrant.definitionPriority")
        #expect(WorkspaceTab.clipboard.helpKeyName(forCore: true) == "core.clipboard.page.help")
        #expect(WorkspaceTab.attachments.helpKeyName(forCore: true) == "core.resources.page.help")
        let legacy = try #require(navigation.legacyPageHelpSource)
        navigation.pageHelp.set(true, source: legacy)
        navigation.isShowingShellPreview = true
        navigation.isShowingShellPreview = false
        let current = try #require(navigation.legacyPageHelpSource)
        #expect(navigation.pageHelp.presentation(for: current) == nil)

        let data = fixture.task
        let tasks = CoreTaskSession(port: data.store, library: data.library)
        let resources = CoreResourceSession(port: data.store, library: data.library, commandBuffer: tasks.commandBuffer)
        let resourceNavigation = WorkspaceNavigation(boardSelection: BoardSelection())
        resourceNavigation.selectedTab = .attachments
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: data.store, objects: data.store,
            search: data.store, navigation: resourceNavigation).makeWorkspace(companions: .init(resources: resources))
        #expect(workspace.resourceSourceReader == nil && workspace.pageHelpSource?.key == "core.resources.page.help")
    }
}

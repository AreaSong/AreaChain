import SwiftUI

/// 侧栏和正文仅使用当前已装配的 Core 页面。新增页签需要明确接入这个列表。
@MainActor
struct IsolatedCoreWorkspace {
    let tasks: CoreTaskSession?
    let workspace: CoreWorkspaceSession?

    var tabs: [WorkspaceTab] {
        var tabs: [WorkspaceTab] = []
        if workspace?.todayAvailable == true { tabs.append(.today) }
        if workspace?.attentionAvailable == true { tabs.append(.pending) }
        if tasks != nil { tabs.append(.allItems) }
        if let workspace, workspace.tasks.recurrence.isAvailable { tabs.append(.calendar) }
        if workspace?.quadrantAvailable == true { tabs.append(.quadrant) }
        if workspace?.ganttAvailable == true { tabs.append(.gantt) }
        if workspace != nil { tabs.append(.diary) }
        if workspace?.collections != nil { tabs.append(.collections) }
        if workspace?.tags != nil { tabs.append(.tags) }
        if workspace?.bookmarks != nil { tabs.append(.bookmarks) }
        if workspace?.resources != nil { tabs.append(.attachments) }
        if workspace?.clipboard != nil { tabs.append(.clipboard) }
        if workspace?.trash != nil { tabs.append(.trash) }
        return tabs
    }

    @ViewBuilder func page(for tab: WorkspaceTab) -> some View {
        if !tabs.contains(tab) {
            unavailablePage
        } else if let workspace, workspace.hasPreview {
            CoreObjectPreviewView(workspace: workspace)
        } else if let workspace, let search = workspace.search, search.isPresented {
            CoreSearchResultsView(workspace: workspace, search: search)
        } else {
            switch tab {
            case .today:
                if let workspace { CoreTodayPage(workspace: workspace) }
            case .pending:
                if let workspace { CoreTaskAttentionPage(workspace: workspace) }
            case .allItems:
                if let tasks { CoreTaskItemsView(session: tasks, workspace: workspace) }
            case .calendar:
                if let workspace { CorePlanCalendarPage(workspace: workspace) }
            case .quadrant:
                if let workspace { CoreQuadrantPage(workspace: workspace) }
            case .gantt:
                if let workspace { CoreGanttPage(workspace: workspace) }
            case .diary:
                if let workspace { CoreRecordsPage(workspace: workspace) }
            case .collections:
                if let workspace, let collections = workspace.collections {
                    CoreCollectionsPage(workspace: workspace, collections: collections)
                }
            case .tags:
                if let workspace, let tags = workspace.tags { CoreTagsPage(workspace: workspace, tags: tags) }
            case .bookmarks:
                if let workspace, let bookmarks = workspace.bookmarks { CoreBookmarksPage(workspace: workspace, bookmarks: bookmarks) }
            case .attachments:
                if let workspace { CoreResourcesPage(workspace: workspace) }
            case .trash:
                if let workspace, let trash = workspace.trash { CoreTrashPage(workspace: workspace, trash: trash) }
            case .clipboard:
                if let workspace, let clipboard = workspace.clipboard {
                    CoreClipboardContent(workspace: workspace, clipboard: clipboard)
                }
            default: unavailablePage
            }
        }
    }

    private var unavailablePage: some View {
        Text("unified.page.unavailable")
            .font(DaybookType.body)
            .foregroundStyle(DaybookPalette.text.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("workspace.core.page.unavailable")
    }
}

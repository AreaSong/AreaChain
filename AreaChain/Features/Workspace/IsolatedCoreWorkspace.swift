import SwiftUI

/// 侧栏和正文仅使用当前已装配的 Core 页面。新增页签需要明确接入这个列表。
@MainActor
struct IsolatedCoreWorkspace {
    let tasks: CoreTaskSession?
    let workspace: CoreWorkspaceSession?

    var tabs: [WorkspaceTab] { workspace?.availableTabs ?? (tasks == nil ? [] : [.allItems]) }

    @ViewBuilder func page(for tab: WorkspaceTab, guide: CoreCommandDiscovery? = nil) -> some View {
        if !tabs.contains(tab), !(tab == .searchGuide && guide != nil) {
            unavailablePage
        } else if let workspace, workspace.hasPreview {
            CoreObjectPreviewView(workspace: workspace)
        } else if let workspace, let search = workspace.search, search.isPresented {
            CoreSearchResultsView(workspace: workspace, search: search)
        } else {
            switch tab {
            case .dashboard:
                if let workspace { CoreDashboardPage(workspace: workspace) }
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
            case .searchGuide:
                if let guide { SearchGuidePage(core: guide) }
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

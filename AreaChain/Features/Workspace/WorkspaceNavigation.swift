import SwiftUI

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case dashboard
    case today
    case pending
    case allItems
    case calendar
    case quadrant
    case gantt
    case diary
    case attachments
    case collections
    case bookmarks
    case clipboard
    case tags
    case privacy
    case dataBackup
    case trash
    case settings
    case shortcuts
    case searchGuide

    var id: String { rawValue }

    var titleKey: LocalizedStringKey { LocalizedStringKey(titleKeyName) }

    /// 页面标题的文案键（字符串形式），供统一搜索候选标签说明目的地。
    var titleKeyName: String {
        switch self {
        case .dashboard: "tab.dashboard"
        case .today: "tab.today"
        case .pending: "tab.pending"
        case .allItems: "tab.allItems"
        case .calendar: "window.calendar"
        case .quadrant: "window.quadrant"
        case .gantt: "window.gantt"
        case .diary: "window.diary"
        case .collections: "collections.title"
        case .bookmarks: "bookmarks.title"
        case .attachments: "window.attachments"
        case .clipboard: "window.clipboard"
        case .tags: "tab.tags"
        case .privacy: "tab.privacy"
        case .dataBackup: "tab.dataBackup"
        case .trash: "window.trash"
        case .settings: "window.settings"
        case .shortcuts: "tab.shortcuts"
        case .searchGuide: "tab.searchGuide"
        }
    }

    var iconName: String {
        switch self {
        case .dashboard: return "rectangle.grid.1x2"
        case .today: return "checklist"
        case .pending: return "clock"
        case .allItems: return "list.bullet"
        case .calendar: return "calendar"
        case .quadrant: return "square.grid.2x2"
        case .gantt: return "chart.bar.xaxis"
        case .diary: return "note.text"
        case .collections: return "folder"
        case .bookmarks: return "bookmark"
        case .attachments: return "paperclip"
        case .clipboard: return "doc.on.clipboard"
        case .tags: return "tag"
        case .privacy: return "lock"
        case .dataBackup: return "externaldrive"
        case .trash: return "trash"
        case .settings: return "gearshape"
        case .shortcuts: return "keyboard"
        case .searchGuide: return "text.magnifyingglass"
        }
    }
}

enum InspectDayPolicy {
    static func pinsTodayWhenInspecting(tab: WorkspaceTab, tagID: UUID?) -> Bool {
        _ = tab
        return tagID != nil
    }

    static func pinsTodayWhenEntering(_ tab: WorkspaceTab) -> Bool {
        tab == .today
    }
}

@Observable
@MainActor
final class WorkspaceNavigation {
    static let shared = WorkspaceNavigation()

    let boardSelection: BoardSelection

    init(boardSelection: BoardSelection) {
        self.boardSelection = boardSelection
    }

    convenience init() {
        self.init(boardSelection: .shared)
    }

    // MARK: - Forwarding Board Inspection Properties
    var inspectingDayKey: String {
        get { boardSelection.inspectingDayKey }
        set { boardSelection.inspectingDayKey = newValue }
    }

    var diaryDayKey: String {
        get { boardSelection.diaryDayKey }
        set { boardSelection.diaryDayKey = newValue }
    }

    var inspectingDiaryID: UUID? {
        get { boardSelection.inspectingDiaryID }
        set { boardSelection.inspectingDiaryID = newValue }
    }

    var discardEditsOnBlur: Bool {
        get { boardSelection.discardEditsOnBlur }
        set { boardSelection.discardEditsOnBlur = newValue }
    }

    // MARK: - Header Bar Title Visibility
    var isInlineTitleVisible: Bool = false
    let pageHelp = WorkspacePageHelp()
    var isShowingShellPreview: Bool = false {
        didSet { if oldValue != isShowingShellPreview { pageHelp.invalidate() } }
    }

    // MARK: - Tab & Filter Navigation
    private(set) var tabGeneration = UUID()
    var selectedTab: WorkspaceTab = .dashboard {
        didSet {
            isShowingShellPreview = false
            if oldValue != selectedTab {
                tabGeneration = UUID()
                invalidateInspectorContext()
                if !preservingSearchPage { releasePageMemory(leaving: oldValue); searchPresentation = nil; navigationObject = nil }
            }
            selectedTagID = nil
            isInlineTitleVisible = (selectedTab == .settings || selectedTab == .trash)
            clearSelection()
            if selectedTab != .diary {
                boardSelection.clearInspectedDiary()
            }
            pinTodayInspectDayIfEnteringTab()
        }
    }

    var selectedTagID: UUID? {
        didSet {
            if oldValue != selectedTagID { invalidateInspectorContext() }
            if selectedTagID != nil {
                isShowingShellPreview = false
                // 点进某个标签会盖住待处理或全部事项，这和顶部搜索不同，要按离开页面处理。
                if !preservingSearchPage { releasePageMemory(leaving: selectedTab) }
                isInlineTitleVisible = false
                boardSelection.clearInspectedDiary()
                pinTodayInspectDay()
            }
            clearSelection()
        }
    }

    /// 今日捕获草稿。顶部搜索会拆掉今日页，草稿不能放在页面 `@State` 里。
    var todayDraft = ""
    var calendarDraft = ""
    var quadrantDrafts: [QuadrantSlot: String] = [:]
    var diaryDraft = BoardComposerDraft()
    /// 待处理的通道和筛选。搜索期间保留；真正离开该页后清空，下次按逾期/即将规则重开。
    var pendingLaneSession: PendingLaneSession?
    var pendingFilter = BoardFilter()
    /// 全部事项筛选。保留和清空的时机与待处理相同。
    var allItemsQuery = ItemsListingQuery(todayKey: DayClock.shared.todayKey)
    /// 今日页“昨天／即将”展开状态：只在显式宿主里使用（见 WorkspaceTodayView）；离开今日页即复位。
    var todaySections = TasksPageSections()
    /// 日历月／周、安排页月份与选择、标签页草稿；同上只在显式宿主里使用，离开对应页面即复位。
    var boardPages = WorkspaceBoardPageState()
    var tagDrafts = WorkspaceTagPageDrafts()
    /// 总览连击或重复事项数要求今日页打开重复事项面板。页面消费后清掉。
    var wantsRecurringList = false
    /// routine.addPanel 请求今日页打开原“新建重复事项”面板（同 wantsRecurringList 的消费方式）。
    var wantsRecurringEditor = false
    /// 总览活动点进回收站时选中的行。离开回收站后清空。
    var focusedTrashID: UUID?

    // MARK: - Global Search
    var wantsTodayComposerFocus: Bool = false

    /// 统一搜索结果页是否盖住页面：由工作台搜索控制器按当前查询写入；nil 与 false 都显示原页面。
    /// 进入或离开结果页时作废检查器上下文（与旧搜索改查询时相同），原页面的选中项不能带进结果页，反之亦然。
    var searchPresentation: Bool? {
        didSet { if (oldValue ?? false) != isSearching { invalidateInspectorContext() } }
    }
    var navigationObject: WorkspaceObjectLocation?
    private var preservingSearchPage = false

    var isSearching: Bool { searchPresentation ?? false }

    func revealSearchDestination(_ tab: WorkspaceTab) {
        preservingSearchPage = true
        searchPresentation = false
        revealTab(tab)
        preservingSearchPage = false
    }

    func restoreSearchPage(_ tab: WorkspaceTab, tag: UUID?) {
        preservingSearchPage = true
        revealTab(tab)
        selectedTagID = tag
        searchPresentation = true
        preservingSearchPage = false
    }

    // MARK: - Task Inspector & Multi-Selection
    var selectedTaskID: UUID?
    var inspectedReference: BoardItemReference?
    var selectedTaskIDs: Set<UUID> = []
    private(set) var selectionAnchorID: UUID?
    private var inspectorPresented = false
    private(set) var isInspectorSpaceAvailable = true
    var isInspectorPresented: Bool {
        get { inspectorPresented }
        set { inspectorPresented = newValue && isInspectorSpaceAvailable }
    }

    var canPresentInspector: Bool { canInspectSelectedTask && isInspectorSpaceAvailable }

    /// 空间只约束呈现；选择、检查日和草稿仍归原所有者，恢复空间不会自动重开。
    func updateInspectorSpace(available: Bool) {
        isInspectorSpaceAvailable = available
        if !available { closeInspector() }
    }
    private(set) var inspectorTargetIDs: Set<UUID> = []

    var contentIdentity: String {
        if isSearching { return "search" }
        if isShowingShellPreview { return "shellPreview" }
        if let selectedTagID { return "tag:" + selectedTagID.uuidString }
        return selectedTab.rawValue
    }

    var supportsTaskInspector: Bool {
        isSearching || isShowingShellPreview || selectedTagID != nil || selectedTab.supportsTaskInspector
    }

    var canInspectSelectedTask: Bool {
        supportsTaskInspector && selectedTaskID.map { inspectorTargetIDs.contains($0) } == true
    }

    func updateInspectorTargets(_ ids: Set<UUID>) {
        let ids = ids.union(navigationObject.map { [$0.inspectorID] } ?? [])
        inspectorTargetIDs = ids
        if let selectedTaskID, !ids.contains(selectedTaskID) {
            self.selectedTaskID = nil
            inspectedReference = nil
            closeInspector()
        }
    }

    private func invalidateInspectorContext() {
        pageHelp.invalidate()
        closeInspector()
        selectedTaskID = nil
        inspectedReference = nil
        inspectorTargetIDs = []
    }
    /// 待处理和全部事项把每一行的真实检查日交给批量打卡。标签清单不设置此项，仍按今天。
    var usesListedCheckDays = false
    var routineCompletionDays: [UUID: String] = [:]

    // MARK: - Navigation & Inspection Actions
    func inspectBoard(_ key: String) {
        boardSelection.inspectBoard(key)
    }

    func inspectDiary(id: UUID, dayKey: String) {
        boardSelection.inspectDiary(id: id, dayKey: dayKey)
    }

    func clearInspectedDiary() {
        boardSelection.clearInspectedDiary()
    }

    func markEscapeCancelsEdits() {
        boardSelection.markEscapeCancelsEdits()
    }

    func consumeEscapeCancelsEdits() -> Bool {
        boardSelection.consumeEscapeCancelsEdits()
    }

    func revealRecurringList() {
        revealTab(.today)
        wantsRecurringList = true
    }

    func revealRecurringEditor() {
        revealTab(.today)
        wantsRecurringEditor = true
    }

    func focusTrash(_ id: UUID) {
        revealTab(.trash)
        focusedTrashID = id
    }

    func revealShellPreview() {
        if !preservingSearchPage { searchPresentation = nil; navigationObject = nil }
        selectedTagID = nil
        isInlineTitleVisible = false
        isShowingShellPreview = true
    }

    func revealTab(_ tab: WorkspaceTab, inspecting taskID: UUID? = nil, dayKey: String? = nil) {
        isShowingShellPreview = false
        if !preservingSearchPage { searchPresentation = nil; navigationObject = nil }
        focusedTrashID = nil
        if tab != .diary {
            boardSelection.clearInspectedDiary()
        }
        if selectedTab != tab {
            selectedTab = tab
        } else {
            selectedTagID = nil
            if InspectDayPolicy.pinsTodayWhenEntering(tab) {
                pinTodayInspectDay()
            }
        }
        // 普通导航可以归位今天；带检查目标的导航必须在归位后恢复调用方的日期。
        if let taskID {
            inspectTask(taskID, dayKey: dayKey)
        }
    }

    /// Inspects a task, optionally synchronizing the inspecting board day in a single call.
    func inspectTask(_ id: UUID, dayKey: String? = nil) {
        inspectedReference = nil
        if let dayKey {
            boardSelection.inspectBoard(dayKey)
        } else if InspectDayPolicy.pinsTodayWhenInspecting(
            tab: selectedTab,
            tagID: selectedTagID
        ) {
            pinTodayInspectDay()
        }
        selectedTaskID = id
        isInspectorPresented = true
    }

    func closeInspector() {
        isInspectorPresented = false
    }

    func toggleSelection(_ id: UUID) {
        if selectedTaskIDs.contains(id) {
            selectedTaskIDs.remove(id)
        } else {
            selectedTaskIDs.insert(id)
        }
        selectionAnchorID = id
    }

    func selectTask(_ id: UUID, in visibleIDs: [UUID], modifiers: TaskSelectionModifiers = []) {
        guard visibleIDs.contains(id) else { return }
        let current = selectedTaskIDs.isEmpty ? Set(selectedTaskID.map { [$0] } ?? []) : selectedTaskIDs
        let anchor = selectionAnchorID ?? (selectedTaskIDs.isEmpty ? selectedTaskID : nil)
        var selection = TaskSelection(ids: current, anchorID: anchor)
        selection.select(id, in: visibleIDs, modifiers: modifiers)
        if modifiers.isEmpty {
            clearSelection()
            inspectTask(id)
        } else {
            selectedTaskIDs = selection.ids
            selectedTaskID = selection.ids.contains(id) ? id : visibleIDs.first { selection.ids.contains($0) }
        }
        selectionAnchorID = selection.anchorID
    }

    func selectAllTasks(in visibleIDs: [UUID]) {
        selectedTaskIDs = Set(visibleIDs)
        selectionAnchorID = visibleIDs.first
    }

    func replaceListedCheckDays(_ days: [UUID: String]) {
        guard !usesListedCheckDays || routineCompletionDays != days else { return }
        usesListedCheckDays = true
        routineCompletionDays = days
    }

    func clearListedCheckDays() {
        guard usesListedCheckDays || !routineCompletionDays.isEmpty else { return }
        usesListedCheckDays = false
        routineCompletionDays = [:]
    }

    /// 待处理和全部事项只给列表允许打卡的重复事项显示完成框。今日、日历等未登记检查日的宿主保持原样。
    func allowsRoutineCompletion(_ id: UUID) -> Bool {
        guard usesListedCheckDays else { return true }
        return routineCompletionDays[id]?.isEmpty == false
    }

    func reconcileTaskSelection(with visibleIDs: [UUID]) {
        let visible = Set(visibleIDs)
        selectedTaskIDs.formIntersection(visible)
        if let selectionAnchorID, !visible.contains(selectionAnchorID) { self.selectionAnchorID = nil }
        if let selectedTaskID, !visible.contains(selectedTaskID) {
            self.selectedTaskID = nil
            inspectedReference = nil
            isInspectorPresented = false
        }
    }

    func clearSelection() {
        selectedTaskIDs.removeAll()
        selectionAnchorID = nil
    }

    private func releasePageMemory(leaving tab: WorkspaceTab) {
        switch tab {
        case .pending:
            pendingLaneSession = nil
            pendingFilter = BoardFilter()
        case .allItems:
            allItemsQuery = ItemsListingQuery(todayKey: DayClock.shared.todayKey)
        case .today:
            todaySections = TasksPageSections()
        case .calendar:
            boardPages.calendarSpan = .month
        case .gantt:
            boardPages.ganttMonth = nil
            boardPages.ganttSelection = TaskSelection()
            boardPages.ganttOrder = []
        case .tags:
            tagDrafts = WorkspaceTagPageDrafts()
        case .trash:
            focusedTrashID = nil
        default:
            break
        }
    }

    private func pinTodayInspectDayIfEnteringTab() {
        guard InspectDayPolicy.pinsTodayWhenEntering(selectedTab) else { return }
        pinTodayInspectDay()
    }

    private func pinTodayInspectDay() {
        boardSelection.inspectBoard(DayClock.shared.todayKey)
    }
}

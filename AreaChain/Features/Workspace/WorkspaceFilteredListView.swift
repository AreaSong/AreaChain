import AppKit
import SwiftData
import SwiftUI

struct WorkspaceFilteredListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(\.workspaceHostContext) private var hostContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var tag: TagItem
    var readOnly = false

    @Query private var todos: [TodoItem]
    @Query private var routines: [DailyRoutine]
    @Query private var diaries: [DiaryEntry]
    @Query(sort: \TagItem.sortOrder) private var tags: [TagItem]
    @Query private var attachments: [AttachmentItem]
    @Query private var checks: [RoutineCheck]

    @WorkspaceNavigationContext private var navigation
    @State private var draftTitle = ""
    @State private var showCompleted = false
    @State private var pendingTrash: PendingTrash?
    @State private var diaryDrafts = DiaryCardDrafts()

    var body: some View {
        let model = makeListModel()
        if readOnly {
            WorkspaceTagReadOnlyList(tag: tag, model: model)
        } else {
            editableContent(model)
        }
    }

    private func editableContent(_ model: WorkspaceFilteredListModel) -> some View {
        DaybookPage(
            titleText: tag.name,
            titleStyle: .page,
            systemImage: tag.isPrivateDiary ? "lock.fill" : "number",
            minWidth: 480,
            minHeight: 480
        ) {
            headerTrailing(model)
        } content: {
            DaybookComposer(
                text: $draftTitle,
                placeholder: "filtered.add.tag",
                onSubmit: addTask
            )
            taskList(model)
        }
        .windowCloseDraft { !draftTitle.isEmpty || diaryDrafts.hasUnsavedChanges }
        .workspaceHeader(
            actions: [WorkspaceHeaderAction(
                id: "tags.selectAll", title: navigation.selectedTaskIDs.isEmpty ? "batch.select.all" : "batch.exit",
                systemImage: "checklist", isEnabled: model.canBatchSelect
            ) {
                if navigation.selectedTaskIDs.isEmpty { navigation.selectAllTasks(in: model.orderedVisibleIDs) }
                else { navigation.clearSelection() }
            }],
            status: AnyView(
                Text("filter.open.count \(model.openCount)")
                    .font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
            )
        )
        .workspaceInspectorTargets(model.orderedVisibleIDs + model.matchingSubtasks.compactMap { $0.todo?.id })
        .confirmMoveToTrash($pendingTrash)
        .refreshBoardOnDayChange()
        .onChange(of: model.orderedVisibleIDs) { _, ids in
            navigation.reconcileTaskSelection(with: ids + model.matchingSubtasks.compactMap { $0.todo?.id })
        }
    }

    private func makeListModel() -> WorkspaceFilteredListModel {
        WorkspaceFilteredListModel.make(
            tag: tag,
            todos: todos,
            routines: routines,
            diaries: diaries,
            checks: checks,
            catalogs: TaskCatalogContext(tags: tags, attachments: attachments, context: modelContext,
                                         attachmentStorage: .resolve(hostContext)),
            locale: locale,
            showCompleted: showCompleted
        )
    }

    private func headerTrailing(_ model: WorkspaceFilteredListModel) -> some View {
        HStack(spacing: 8) {
            Text("filter.open.count \(model.openCount)")
                .font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary)

            if model.canBatchSelect {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        if navigation.selectedTaskIDs.isEmpty {
                            navigation.selectAllTasks(in: model.orderedVisibleIDs)
                        } else {
                            navigation.clearSelection()
                        }
                    }
                } label: {
                    Image(systemName: navigation.selectedTaskIDs.isEmpty ? "checklist" : "checklist.checked")
                }
                .buttonStyle(DaybookButtonStyle(navigation.selectedTaskIDs.isEmpty ? .icon : .iconActive, size: .compact))
                .help(navigation.selectedTaskIDs.isEmpty ? "batch.select.all" : "batch.exit")
                .accessibilityLabel(navigation.selectedTaskIDs.isEmpty ? "batch.select.all" : "batch.exit")
            }
        }
    }

    private func addTask() {
        let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let todayKey = DayClock.shared.todayKey
        guard DayBoardMutations.addCapturedTodo(
            text: title, dayKey: todayKey, context: modelContext,
            tagIDs: [tag.id]
        ) else { return }
        draftTitle = ""
    }

    // MARK: - Task List

    private func taskList(_ model: WorkspaceFilteredListModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if model.isEmpty {
                    DaybookEmptyState(
                        title: "empty.filtered.todos",
                        systemImage: "tag"
                    )
                    .padding(.top, 40)
                } else {
                    taggedOpenRows(model.openRows, model: model)
                    completedSection(model.doneRows, model: model)
                    subtaskSection(model)
                    diarySection(model)
                }
            }
            .padding(.vertical, 2)
        }
        .daybookScroll()
        .environment(\.boardReorderEntries, reorderEntries(model))
        .modifier(FilteredListKeys(
            orderedIDs: model.orderedVisibleIDs,
            hasRows: !model.orderedVisibleIDs.isEmpty
        ) { keyCode in
            handleListKey(keyCode, model: model)
        })
    }

    private func reorderEntries(_ model: WorkspaceFilteredListModel) -> [ManualOrderEntry] {
        model.openRows.map { row in
            switch row {
            case .todo(let todo):
                ManualOrderEntry(id: todo.id, dayKey: todo.dayKey, sortOrder: todo.sortOrder)
            case .resident(let routine):
                ManualOrderEntry(id: routine.id, dayKey: "", sortOrder: routine.sortOrder)
            }
        }
    }

    @ViewBuilder
    private func taggedOpenRows(_ rows: [BoardRow], model: WorkspaceFilteredListModel) -> some View {
        if !rows.isEmpty {
            ForEach(rows, id: \.listID) { row in
                taggedRow(row, model: model)
            }
        }
    }

    @ViewBuilder
    private func taggedRow(_ row: BoardRow, model: WorkspaceFilteredListModel) -> some View {
        switch row {
        case .todo(let todo):
            todoRowView(todo, isDone: todo.isDone, model: model)
        case .resident(let routine):
            routineRowView(routine, model: model)
        }
    }

    @ViewBuilder
    private func subtaskSection(_ model: WorkspaceFilteredListModel) -> some View {
        if !model.matchingSubtasks.isEmpty {
            DaybookSectionHeader(title: "drawer.subtasks.title", icon: "checklist", count: model.matchingSubtasks.count)
                .padding(.top, 8)
            ForEach(model.matchingSubtasks) { subtask in
                VStack(alignment: .leading, spacing: 3) {
                    if let parent = subtask.todo {
                        Button(parent.title) { navigation.inspectTask(parent.id) }
                            .buttonStyle(DaybookButtonStyle(.subtle, size: .compact))
                    }
                    SubtaskRowView(
                        subtask: subtask, onToggle: { DayBoardMutations.toggleSubtask(subtask) },
                        onUpdateTitle: { DayBoardMutations.editSubtask(subtask, title: $0) },
                        onDelete: { DayBoardMutations.deleteSubtask(subtask) }
                    )
                }
                .padding(6)
            }
        }
    }

    @ViewBuilder
    private func diarySection(_ model: WorkspaceFilteredListModel) -> some View {
        if !model.matchingDiaries.isEmpty {
            DaybookSectionHeader(title: "tab.diary", icon: "note.text", count: model.matchingDiaries.count)
                .padding(.top, 8)
            ForEach(model.matchingDiaries) { entry in
                DiaryNoteCard(
                    entry: entry,
                    activeTags: Catalog.liveTags(tags),
                    attachments: attachments,
                    onDelete: {
                        pendingTrash = .diary(entry, tags: { Array(tags) }, locale: locale) {
                            DayBoardMutations.deleteDiary(entry)
                        }
                    },
                    privacyTags: Array(tags),
                    draftStore: diaryDrafts
                )
            }
        }
    }

    @ViewBuilder
    private func completedSection(_ doneRows: [BoardRow], model: WorkspaceFilteredListModel) -> some View {
        if !doneRows.isEmpty {
            Button {
                withAnimation(DaybookMotion.animation(reduceMotion)) {
                    showCompleted.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: showCompleted ? "chevron.down" : "chevron.right")
                        .font(DaybookType.micro.weight(.bold))
                        .foregroundStyle(DaybookPalette.text.secondary)
                    Text("stamp.completed \(doneRows.count)")
                        .font(DaybookType.caption.weight(.medium))
                        .foregroundStyle(DaybookPalette.text.secondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain) // control: 已完成折叠头，整行点击
            .padding(.top, 8)

            if showCompleted {
                ForEach(doneRows, id: \.listID) { row in
                    taggedRow(row, model: model)
                }
            }
        }
    }

    private func isRowSelected(_ id: UUID) -> Bool {
        navigation.selectedTaskIDs.contains(id) ||
            (navigation.selectedTaskIDs.isEmpty && navigation.selectedTaskID == id)
    }

    private func todoRowView(_ todo: TodoItem, isDone: Bool, model: WorkspaceFilteredListModel) -> some View {
        let display = TodoRowDisplayOptions(
            isDone: isDone,
            selection: TaskRowSelectionState(isSelected: isRowSelected(todo.id)),
            dragPayload: BoardReorderToken.encode(todo.id)
        )
        let actions = TodoRowActions(
            onSelect: { selectRow(todo.id, modifiers: $0, visibleIDs: model.orderedVisibleIDs) },
            onDelete: {
                if navigation.selectedTaskIDs.contains(todo.id) && navigation.selectedTaskIDs.count > 1 {
                    confirmTrashBatch(model)
                } else {
                    pendingTrash = PendingTrash(title: todo.title) {
                        DayBoardMutations.trashTodo(todo)
                        navigation.clearSelection()
                    }
                }
            }
        )
        return TaskRowFactory.todo(TodoRowContext(
            todo: todo,
            todayKey: model.todayKey,
            catalogs: model.catalogs,
            display: display,
            actions: actions
        ))
    }

    private func routineRowView(_ routine: DailyRoutine, model: WorkspaceFilteredListModel) -> some View {
        let snapshot = routine.snapshot
        let dueToday = DayBoardLogic.isRoutineDue(snapshot, on: model.todayKey)
        let isDone = model.checkIndex.isClosed(routineId: routine.id, dayKey: model.todayKey)
        let schedule = RoutineScheduleContext(
            todayKey: model.todayKey,
            checkDayKey: model.todayKey,
            checks: model.checks,
            locale: model.locale,
            lookups: model.routineLookups(for: routine.id)
        )
        let display = RoutineRowDisplayOptions(
            isDone: isDone,
            selection: TaskRowSelectionState(isSelected: isRowSelected(routine.id)),
            allowsCompletion: dueToday,
            dragPayload: BoardReorderToken.encode(routine.id)
        )
        let actions = RoutineRowActions(
            onSelect: { selectRow(routine.id, modifiers: $0, visibleIDs: model.orderedVisibleIDs) },
            onDelete: {
                if navigation.selectedTaskIDs.contains(routine.id) && navigation.selectedTaskIDs.count > 1 {
                    confirmTrashBatch(model)
                } else {
                    pendingTrash = PendingTrash(title: routine.title) {
                        DayBoardMutations.trashRoutine(routine)
                        navigation.clearSelection()
                    }
                }
            },
            onSkip: dueToday && !isDone ? {
                DayBoardMutations.skipRoutine(routine, on: model.todayKey, checks: model.checks, context: modelContext)
            } : nil
        )
        return TaskRowFactory.routine(RoutineRowContext(
            routine: routine,
            schedule: schedule,
            catalogs: model.catalogs,
            display: display,
            actions: actions
        ))
    }

    private func selectRow(_ id: UUID, modifiers: TaskSelectionModifiers, visibleIDs: [UUID]) {
        navigation.selectTask(id, in: visibleIDs, modifiers: modifiers)
    }

    private func handleListKey(_ keyCode: UInt16, model: WorkspaceFilteredListModel) {
        let ids = model.orderedVisibleIDs
        switch keyCode {
        case ItemsListKey.arrowDown, ItemsListKey.arrowUp:
            let delta = keyCode == ItemsListKey.arrowDown ? 1 : -1
            let index = navigation.selectedTaskID.flatMap { ids.firstIndex(of: $0) } ?? (delta > 0 ? -1 : ids.count)
            let next = min(max(index + delta, 0), max(ids.count - 1, 0))
            guard ids.indices.contains(next) else { return }
            navigation.selectedTaskID = ids[next]
            navigation.clearSelection()
            if navigation.isInspectorPresented {
                navigation.inspectTask(ids[next])
            }
        case ItemsListKey.space:
            guard let id = navigation.selectedTaskID else { return }
            if let todo = model.openRows.compactMap({ row -> TodoItem? in
                if case .todo(let item) = row, item.id == id { return item }
                return nil
            }).first {
                _ = DayBoardMutations.toggleTodo(todo)
            } else if let routine = model.openRows.compactMap({ row -> DailyRoutine? in
                if case .resident(let item) = row, item.id == id { return item }
                return nil
            }).first, DayBoardLogic.isRoutineDue(routine.snapshot, on: model.todayKey) {
                _ = DayBoardMutations.toggleRoutine(routine, on: model.todayKey, checks: model.checks, context: modelContext)
            }
        case ItemsListKey.returnKey:
            if let id = navigation.selectedTaskID { navigation.inspectTask(id) }
        case ItemsListKey.delete:
            confirmTrashBatch(model)
        case ItemsListKey.escape:
            if navigation.isInspectorPresented {
                navigation.closeInspector()
            } else {
                navigation.selectedTaskID = nil
                navigation.clearSelection()
            }
        default:
            break
        }
    }

    private func confirmTrashBatch(_ model: WorkspaceFilteredListModel) {
        let selectedIDs = navigation.selectedTaskIDs
        if selectedIDs.count > 1 {
            let title = L10n.format("batch.selected %lld", locale: locale, selectedIDs.count)
            pendingTrash = PendingTrash(title: title) {
                guard DayBoardMutations.batchTrash(selectedIDs, todos: todos, routines: routines) else { return }
                navigation.clearSelection()
            }
        } else if let id = navigation.selectedTaskID ?? selectedIDs.first {
            if let todo = todos.first(where: { $0.id == id }) {
                pendingTrash = PendingTrash(title: todo.title) {
                    DayBoardMutations.trashTodo(todo)
                    navigation.clearSelection()
                }
            } else if let routine = routines.first(where: { $0.id == id }) {
                pendingTrash = PendingTrash(title: routine.title) {
                    DayBoardMutations.trashRoutine(routine)
                    navigation.clearSelection()
                }
            }
        }
    }
}

private final class FilteredKeySink {
    var hasRows = false
    var perform: (UInt16) -> Void = { _ in }
}

private struct FilteredListKeys: ViewModifier {
    @WorkspaceNavigationContext private var navigation
    var orderedIDs: [UUID]
    var hasRows: Bool
    var perform: (UInt16) -> Void
    @State private var token: Any?
    @State private var hostWindow: NSWindow?
    @State private var sink = FilteredKeySink()

    func body(content: Content) -> some View {
        sink.hasRows = hasRows
        sink.perform = perform
        return content
            .background(KeyWindowHost { hostWindow = $0 })
            .onAppear {
                token = BoardKeyMonitor.install(existing: token) { event in
                    guard hostWindow == nil || event.window === hostWindow else { return event }
                    let context = ItemsListKeyContext(
                        responderClaimsKeys: ItemsListKeyRouting.responderClaimsKeys(NSApp.keyWindow?.firstResponder),
                        hasRows: sink.hasRows,
                        hasSelection: navigation.selectedTaskID != nil,
                        hasMultiSelection: !navigation.selectedTaskIDs.isEmpty,
                        inspectorPresented: navigation.isInspectorPresented
                    )
                    guard ItemsListKeyRouting.consumes(event.keyCode, context: context) else { return event }
                    sink.perform(event.keyCode)
                    return nil
                }
            }
            .onDisappear {
                BoardKeyMonitor.remove(token)
                token = nil
            }
    }
}

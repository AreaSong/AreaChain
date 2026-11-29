import SwiftData
import SwiftUI

/// 今日页的重复事项管理面板。关闭只收起面板并回到今日，不提交输入框里尚未回车的草稿。
struct ResidentsPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \DailyRoutine.sortOrder) private var routines: [DailyRoutine]
    @State private var draft = ""

    private var items: [DailyRoutine] {
        routines.filter { $0.deletedAt == nil }.sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        DaybookPage(title: "tab.residents", subtitle: "residents.hint") {
            Button("common.close", action: close)
                .buttonStyle(DaybookButtonStyle(.subtle, size: .compact))
        } content: {
            DaybookComposer(text: $draft, placeholder: "resident.add", onSubmit: add)
            if items.isEmpty {
                DaybookEmptyState(title: "residents.empty", systemImage: "repeat")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                List {
                    ForEach(items, id: \.id) { routine in
                        ResidentEditorRow(routine: routine)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                    .onMove(perform: move)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .daybookScroll()
            }
        }
        .windowCloseDraft { !draft.isEmpty }
    }

    private func close() {
        dismiss()
    }

    private func add() {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let order = Catalog.nextSortOrder(routines.map(\.sortOrder))
        if DayBoardMutations.addCapturedRoutine(text: title, sortOrder: order, context: modelContext) {
            draft = ""
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        DayBoardMutations.reorderRoutines(items, from: source, to: destination)
    }
}

private struct ResidentEditorRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.modelContext) private var modelContext
    @WorkspaceNavigationContext private var navigation
    @Query private var checks: [RoutineCheck]
    var routine: DailyRoutine

    @State private var titleDraft = ""
    @State private var titleFocused = false
    @State private var pickingTime = false
    @State private var pendingTrash: PendingTrash?

    private var isSelected: Bool {
        navigation.selectedTaskID == routine.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow
            scheduleRow
        }
        .padding(10)
        .daybookSurface(.card, isSelected: isSelected, configure: { $0.radius = DaybookRadius.small })
        .windowCloseDraft { titleFocused && !titleDraft.utf8.elementsEqual(routine.title.utf8) }
        .onAppear { titleDraft = routine.title }
        .onChange(of: routine.title) { _, value in
            if titleDraft != value { titleDraft = value }
        }
        .popover(isPresented: $pickingTime) {
            DaybookTimePicker("row.time", minutes: timeBinding)
                .environment(\.locale, locale)
                .padding(DaybookMetrics.TimePicker.popoverPadding)
                .frame(minWidth: DaybookMetrics.TimePicker.popoverMinimumWidth)
        }
        .confirmMoveToTrash($pendingTrash)
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            SyntaxTextField(
                text: $titleDraft, placeholder: L10n.string("residents.rename", locale: locale),
                focused: $titleFocused, onSubmit: saveTitle,
                onEscape: {
                    titleDraft = routine.title
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
            )
            .onChange(of: titleFocused) { _, focused in
                if !focused { saveTitle() }
            }
            Toggle("residents.enabled", isOn: enabledBinding)
                .toggleStyle(DaybookToggleStyle(hiddenLabel: "residents.enabled"))
                .labelsHidden()
                .help("residents.enabled")
            DaybookIconButton(
                systemName: "sidebar.trailing",
                label: "drawer.inspector.toggle",
                size: .regular,
                isActive: isSelected
            ) {
                navigation.inspectTask(routine.id)
            }
            DaybookIconButton(systemName: "trash", label: "row.delete", role: .destructive, action: requestTrash)
        }
    }

    private var scheduleRow: some View {
        HStack(spacing: 8) {
            TaskDetailWeekdayPicker(
                resolvedMask: routine.resolvedWeekdayMask,
                onUpdateMask: { DayBoardMutations.setWeekdayMask(routine, mask: $0) },
                showsTitle: false,
                accessibilityTitle: "residents.days"
            )
            Spacer(minLength: 8)
            timeControls
        }
        .font(DaybookType.subtitle)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { routine.isEnabled },
            set: { next in
                DayBoardMutations.setRoutineEnabled(
                    routine,
                    enabled: next,
                    todayKey: DayClock.shared.todayKey,
                    checks: checks,
                    context: modelContext
                )
            }
        )
    }

    private var timeBinding: Binding<Int?> {
        Binding(
            get: { routine.remindMinutes },
            set: { setRemind($0) }
        )
    }

    @ViewBuilder
    private var timeControls: some View {
        Button("row.time.set") {
            if routine.remindMinutes == nil {
                setRemind(RemindMinutes.from(date: .now))
            }
            pickingTime = true
        }
        .buttonStyle(DaybookButtonStyle(.subtle, size: .compact))
        if let minutes = routine.remindMinutes {
            Text(RemindMinutes.label(minutes, locale: locale))
                .foregroundStyle(DaybookPalette.text.secondary)
                .monospacedDigit()
            Button("row.time.clear") { setRemind(nil) }
                .buttonStyle(DaybookButtonStyle(.subtle, size: .compact))
        }
    }

    private func saveTitle() {
        // 聚焦后取消或未修改就失焦，不得重新解释旧标题中的字面语法。
        guard titleDraft != routine.title else { return }
        let next = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if next.isEmpty {
            titleDraft = routine.title
            return
        }
        if DayBoardMutations.editRoutineWithSyntax(routine, rawInput: next) { titleDraft = routine.title }
    }

    private func requestTrash() {
        pendingTrash = PendingTrash(title: routine.title) {
            DayBoardMutations.trashRoutine(routine)
            if navigation.selectedTaskID == routine.id {
                navigation.selectedTaskID = nil
                navigation.closeInspector()
            }
        }
    }

    private func setRemind(_ minutes: Int?) {
        DayBoardMutations.setRemind(routine, minutes: minutes)
    }

}

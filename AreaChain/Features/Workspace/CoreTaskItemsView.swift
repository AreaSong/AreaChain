import ApplicationCore
import CoreContracts
import SwiftUI

/// 共享核心替换原工作台全部事项的数据入口；仅在显式装配会话时呈现。
struct CoreTaskItemsView: View {
    @Environment(\.locale) private var locale
    @Bindable var session: CoreTaskSession
    var workspace: CoreWorkspaceSession?
    @State private var focused = false
    @State private var bodyFocused = false

    var body: some View {
        @Bindable var createDraft = session.createDraft
        DaybookPage(title: "tab.allItems", systemImage: "list.bullet", minWidth: 480, minHeight: 480) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookInputShell(kind: .composer, focused: focused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $session.createTitle, placeholder: L10n.string("core.tasks.title", locale: locale), focus: $focused,
                    onSubmit: create, allowsShiftNewline: false)
            }, trailing: {
                Button("core.task.create", action: create).buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            })
            CoreTaskBodyInput(text: $session.createBody, focused: $bodyFocused, submit: create)
                .frame(height: DaybookMetrics.inputHeight * 2)
            Toggle("core.task.allowSkip", isOn: $createDraft.allowsSkipping)
                .toggleStyle(DaybookToggleStyle(.checkbox))
                .accessibilityIdentifier("core.task.allowSkip")
            if session.recurrence.isAvailable { CoreTaskRecurrenceCreateControls(session: session) }
            Text(verbatim: session.feedbackText(locale: locale)).font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary).accessibilityIdentifier("core.tasks.feedback")
            if session.hasStandalonePendingWrite {
                HStack {
                    Button("core.task.resolve") { session.invoke(.resolve) }
                    Button("core.task.retry") { session.invoke(.retry) }
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .disabled(session.taskGroup.recoveryIsBlocked)
            }
            if let draft = session.activeSharedDraft {
                CoreTaskEditor(session: session, draft: draft, execution: session.activeEditDraft, workspace: workspace)
            }
            CoreTaskRetainedDrafts(session: session, workspace: workspace)
            CoreDetachedReminderDrafts(session: session, navigation: workspace?.navigation)
            if session.recycling.isAvailable { CoreTaskRecycleScopes(session: session) }
            if session.recycling.showingRecycled {
                CoreTaskRecycledRows(session: session, navigation: workspace?.navigation)
            } else {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    if let workspace { CoreTaskFilterBar(workspace: workspace) }
                    CoreTaskPlanDayFilter(session: session)
                    if session.recurrence.isAvailable { CoreTaskPlanRangeControls(session: session) }
                    if let range = session.recurrence.range {
                        if range.filter == session.taskFilters.value(for: .allItems) {
                            CoreTaskPlanRangeRows(session: session, range: range, navigation: workspace?.navigation)
                        }
                    } else if session.usesTaskCatalog, let workspace {
                        CoreTaskCatalogView(workspace: workspace)
                    } else {
                        taskListEmptyState
                        ForEach(session.visibleItems, id: \.occurrence.reference) { item in
                            CoreTaskItemRow(session: session, item: item, navigation: workspace?.navigation)
                        }
                    }
                    if showsMore {
                        Button("core.task.more") { session.invoke(.more) }
                    }
                }
            }
                    }
                }
                .onChange(of: revealedObject) { _, object in
                    if let object {
                        scroll.scrollTo(object)
                        session.taskCatalog.reveal = nil
                    }
                }
            }
        }
        .workspaceHeader(actions: [
            .init(id: "task.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise", perform: { session.invoke(.refresh) }),
            .init(id: "task.reconnect", title: "core.task.reconnect", systemImage: "externaldrive", perform: { session.invoke(.reconnect) })
        ])
    }

    private var revealedObject: ObjectRef? {
        guard session.usesTaskCatalog, let object = session.taskCatalog.reveal,
              session.taskCatalog.items.contains(where: { $0.object == object }) else { return nil }
        return object
    }

    private var showsMore: Bool {
        if session.usesTaskCatalog, let workspace, session.taskCatalog.isReading(in: workspace) { return false }
        return session.recurrence.range.map({ $0.filter == session.taskFilters.value(for: .allItems) && $0.next != nil })
            ?? session.listHasMore
    }

    @ViewBuilder private var taskListEmptyState: some View {
        if session.visibleItems.isEmpty, !session.listHasMore, !session.listIsFiltered || session.taskFilters.list != nil {
            DaybookEmptyState(title: session.listIsFiltered ? "core.task.filter.empty" :
                session.listItems.isEmpty ? "core.task.list.empty" : "core.task.list.searchEmpty", compact: true, alignment: .leading)
        }
    }

    private func create() {
        session.createFromDraft()
    }
}

private struct CoreTaskPlanDayFilter: View {
    let session: CoreTaskSession
    @Environment(\.locale) private var locale
    @State private var day = ""
    @State private var zone = ""
    @State private var dayFocused = false
    @State private var zoneFocused = false

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack(spacing: DaybookSpacing.sm) {
                field("core.task.list.dateField", text: $day, focused: $dayFocused)
                field("core.task.list.zoneField", text: $zone, focused: $zoneFocused)
            }
            HStack(spacing: DaybookSpacing.sm) {
                Button("core.task.list.filter", action: apply)
                    .disabled(day.isEmpty || zone.isEmpty)
                    .accessibilityIdentifier("core.task.list.filter")
                if session.planDayQuery != nil {
                    Button("core.task.list.all") { session.invoke(.list) }
                        .accessibilityIdentifier("core.task.list.all")
                }
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            if let query = session.planDayQuery {
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text(L10n.format("core.task.list.dayScope", locale: locale, CoreRecordDates.key(query.day), query.zone.identifier))
                    if !session.listIsFiltered || !session.listItems.isEmpty || !session.listHasMore && session.taskFilters.list != nil {
                        Text(L10n.format("core.task.list.loaded", locale: locale, session.listItems.count))
                    }
                }
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("core.task.list.scope")
            }
        }
        .onChange(of: session.planDayQuery, initial: true) { _, query in
            day = query.map { CoreRecordDates.key($0.day) } ?? ""
            zone = query?.zone.identifier ?? ""
        }
    }

    private func field(_ key: String, text: Binding<String>, focused: Binding<Bool>) -> some View {
        DaybookInputShell(kind: .search, focused: focused.wrappedValue, leading: { EmptyView() }, field: {
            DaybookTextField(text: text, placeholder: L10n.string(String.LocalizationValue(key), locale: locale),
                focus: focused, onSubmit: apply, allowsShiftNewline: false)
                .accessibilityLabel(Text(LocalizedStringKey(key)))
                .accessibilityIdentifier(key)
        }, trailing: { EmptyView() })
    }

    private func apply() {
        session.invoke(.list, input: .init(fields: ["plan-day": day, "zone": zone]))
    }
}

struct CoreTaskItemRow: View {
    @Bindable var session: CoreTaskSession
    let item: TaskAggregateSnapshot
    var inRange = false
    var navigation: WorkspaceNavigation?

    var body: some View {
        let ticket = CoreTaskRangeTicket(.recorded(item), in: session, navigation: navigation, inRange: inRange)
        HStack(spacing: DaybookSpacing.sm) {
            CoreTaskStateControls(session: session, item: .recorded(item), inRange: inRange, navigation: navigation)
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Text(item.definition.title).font(DaybookType.body).foregroundStyle(DaybookPalette.text.primary)
                if item.occurrence.state != .pending {
                    Text(item.occurrence.state.labelKey).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
                if item.definition.priority != .unmarked {
                    Text(LocalizedStringKey(item.definition.priority.labelKey)).font(DaybookType.badge)
                        .foregroundStyle(DaybookPalette.text.secondary)
                        .accessibilityIdentifier("core.task.priority.badge")
                }
                CoreTaskTimingRows(timing: item.occurrence.timing)
            }
            Spacer()
            Button("core.task.edit") {
                var input = CoreTaskActionInput(beforeLifecycleAction: {
                    var check = CoreTaskActionInput()
                    guard ticket.qualify(&check, in: session) else { throw TaskPlanDayQueryError.staleCursor }
                }, target: item.occurrence.reference, snapshot: item)
                guard ticket.qualify(&input, in: session) else { return }
                session.invoke(.open, input: input)
            }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier("core.task.edit")
        }
        .padding(DaybookSpacing.sm)
        .background(DaybookPalette.fill.surface, in: RoundedRectangle(cornerRadius: DaybookRadius.card))
    }
}

private struct CoreTaskBodyInput: View {
    @Environment(\.locale) private var locale
    @Binding var text: String
    @Binding var focused: Bool
    var submit: () -> Void
    @State private var autocomplete = SyntaxAutocompleteState()

    var body: some View {
        DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextEditor(text: $text, focused: $focused,
                placeholder: L10n.string("core.tasks.body", locale: locale), autocomplete: autocomplete,
                availableTags: [], highlightsSyntax: false, onSubmit: submit)
        }, trailing: { EmptyView() })
    }
}

private struct CoreTaskEditor: View {
    @Environment(\.locale) private var locale
    @Bindable var session: CoreTaskSession
    @Bindable var draft: CoreTaskSharedDraft
    var execution: CoreTaskEditDraft?
    var workspace: CoreWorkspaceSession?
    @State private var titleFocused = false
    @State private var bodyFocused = false

    var body: some View {
        let ticket = CoreTaskSharedTicket(draft, in: session, navigation: workspace?.navigation)
        VStack(spacing: DaybookSpacing.sm) {
            if let workspace, let origin = workspace.currentTaskCatalogReturn {
                let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                Button("core.task.catalog.back") {
                    workspace.invokeTaskCatalog(.back, input: .init(returnID: origin.id, returnInput: submitted))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.task.catalog.back")
            }
            if let workspace, let origin = workspace.currentAttentionReturn {
                let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                Button("core.pending.back") {
                    workspace.invokeAttention(.back, input: .init(returnID: origin.id, returnInput: submitted))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.pending.back")
            }
            if let workspace { CoreDashboardBackButton(workspace: workspace) }
            if let workspace, let origin = workspace.currentTodayReturn {
                let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                Button("core.today.back") {
                    workspace.invokeToday(.back, input: .init(returnID: origin.id, returnInput: submitted))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.today.back")
            }
            if let workspace {
                ForEach(CoreTodayPreviewKind.allCases, id: \.self) { kind in
                    if let id = workspace.todayPreviewReturnID(kind) {
                        let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                        Button("core.today.back") {
                            workspace.invokeTodayPreview(kind, .back, input: .init(returnID: id, returnInput: submitted))
                        }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                        .accessibilityIdentifier("core.today." + kind.rawValue + ".back")
                    }
                }
            }
            if let workspace, let origin = workspace.currentCalendarReturn {
                let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                Button("core.calendar.back") {
                    workspace.invokeCalendar(.back, input: .init(returnID: origin.id, returnInput: submitted))
                }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.calendar.back")
            }
            if let workspace, let origin = workspace.currentQuadrantReturn {
                let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                Button("core.quadrant.back") {
                    workspace.invokeQuadrant(.back, input: .init(returnID: origin.id, returnInput: submitted))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.quadrant.back")
            }
            if let workspace, let origin = workspace.currentGanttReturn {
                let buffer = session.commandBuffer, submitted = buffer.capture(buffer.text)
                Button("core.gantt.back") {
                    workspace.invokeGantt(.back, input: .init(returnID: origin.id, returnInput: submitted))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.gantt.back")
            }
            if draft.baseline.definition.kind == .repeating {
                HStack {
                    DaybookSectionHeader(title: "core.task.definition.shared", icon: "repeat")
                    Spacer()
                    if let workspace, let source = workspace.definitionSearchReturn {
                        Button("core.task.definition.backToSearch") {
                            if source == workspace.definitionSearchReturn { workspace.invokePreviewClose() }
                        }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    }
                }
            }
            DaybookInputShell(kind: .editor, focused: titleFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $draft.title, placeholder: L10n.string("core.tasks.title", locale: locale),
                    focus: $titleFocused, onSubmit: { save(ticket) }, allowsShiftNewline: false)
            }, trailing: { EmptyView() })
            if let execution {
                CoreTaskTimingRows(timing: execution.baseline.occurrence.timing, identifierPrefix: "core.task.detail", showsEmptyFields: true)
                CoreTaskReminderControls(session: session, draft: execution, navigation: workspace?.navigation)
            }
            if draft.baseline.definition.kind == .repeating, session.recurrence.isAvailable {
                CoreTaskRecurrenceCreateControls(session: session, series: ticket).id(draft.object)
            }
            CoreTaskPriorityControls(session: session, shared: draft, execution: execution, navigation: workspace?.navigation)
            if session.taskParents.isEnabled { CoreTaskParentDetails(session: session) }
            if session.recycling.isAvailable {
                Button("core.task.recycle") {
                    guard ticket.matches(in: session) else { return }
                    session.invoke(.recycle, input: .init(expectedDefinition: ticket.content.definition.reference))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier("core.task.recycle")
            }
            if let workspace { workspace.tagControls(for: draft.baseline.definition.reference.object, kind: .task) }
            CoreDocumentEditor(editor: draft.document, actions: editorActions(ticket))

        }
    }

    private func editorActions(_ ticket: CoreTaskSharedTicket) -> CoreDocumentEditorActions {
        let save = { self.save(ticket) }, discard = { self.discard(ticket) }
        if let workspace { return workspace.documentActions(draft.document, save: save, discard: discard) }
        return .init(apply: { operation in
            do { try CoreDocumentOperations.apply(operation, to: draft.document) }
            catch { session.reportFeedback("content.operation.failed") }
        }, save: save, discard: discard, insertReference: {}, changeReference: { _ in },
            openReference: { _ in }, locate: { _ in }, referenceTitle: { _ in "↗" })
    }
    private var target: CoreTaskActionInput {
        if let execution, draft.baseline.definition.kind == .oneTime { return .init(target: execution.baseline.occurrence.reference) }
        return .init(definitionDraft: draft.object)
    }

    private func save(_ ticket: CoreTaskSharedTicket) {
        if ticket.matches(in: session) { session.invoke(.draftSave, input: target) }
    }

    private func discard(_ ticket: CoreTaskSharedTicket) {
        if ticket.matches(in: session) { session.invoke(.draftDiscard, input: target) }
    }
}

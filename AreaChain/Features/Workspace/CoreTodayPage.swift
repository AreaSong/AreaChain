import AppKit
import ApplicationCore
import Domain
import SwiftUI

struct CoreTodayPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    @State private var clockSignal = UUID()
    private var lane: CorePlanBrowseSession { workspace.tasks.today }

    var body: some View {
        let source = workspace.todaySource
        let rows = lane.dayRows()
        DaybookPage(minWidth: 0, minHeight: 0) {
            if let context = lane.context, lane.hasCurrentDate(context) {
                Text(verbatim: CorePlanDateLabel.text(CoreRecordDates.key(context.day), template: "yMMMdEEE", locale: locale)
                     + " · " + context.zone.identifier)
                    .font(DaybookType.subtitle).accessibilityIdentifier("core.today.day")
            }
            feedback
            list(rows.scheduled, unresolved: rows.unresolved, source: source)
        }
        .workspaceHeader(actions: [
            .init(id: "today.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") {
                act(.refresh, .init(source: lane.context == nil ? nil : source))
            }
        ])
        .task(id: clockSignal) { await observeDayBoundary() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in wakeClock(force: true) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in wakeClock() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in wakeClock() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in wakeClock() }
        .onChange(of: workspace.tasks.documentPortGeneration) { _, _ in wakeClock() }
        .quadrantKeys(ids: (rows.scheduled + rows.unresolved).map(\.reference),
            focusedID: Binding(get: { lane.occurrence }, set: { selected in
                if let item = selected.flatMap(lane.item) { act(.select, .init(item: item, source: source)) }
                else if selected == nil { act(.clearSelection, .init(source: source)) }
            }), onToggle: { act(.complete, .init(source: source)) }, onInspect: { act(.open, .init(source: source)) }, requiresHost: true)
        .accessibilityIdentifier("core.today.page")
    }

    @ViewBuilder private var feedback: some View {
        if let error = lane.messageKey, lane.hasCurrentDate(lane.context) {
            Text(LocalizedStringKey(error)).font(DaybookType.caption).accessibilityIdentifier("core.today.status")
        } else if !lane.isComplete {
            Text(lane.canExtend ? "core.task.recurrence.incomplete" : "core.calendar.loading")
                .font(DaybookType.caption).accessibilityIdentifier("core.today.status")
        }
        if !["core.tasks.ready", "core.today.ready"].contains(workspace.tasks.messageKey),
           workspace.tasks.messageKey != lane.messageKey {
            Text(verbatim: workspace.tasks.feedbackText(locale: locale))
                .font(DaybookType.caption).accessibilityIdentifier("core.today.action-feedback")
        }
    }

    private func list(_ scheduled: [TaskRecurrencePlanItem], unresolved: [TaskRecurrencePlanItem],
                      source: CorePlanBrowseSource) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    if let counts = lane.todayScheduleCounts {
                        if scheduled.isEmpty, unresolved.isEmpty {
                            DaybookEmptyState(title: "core.task.list.empty", compact: true, alignment: .leading)
                                .accessibilityIdentifier("core.today.empty")
                        } else if !scheduled.isEmpty {
                            stateCounts(counts)
                        }
                    }
                    ForEach(scheduled, id: \.reference) { row($0, source: source).id($0.reference) }
                    if !unresolved.isEmpty {
                        DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
                        ForEach(unresolved, id: \.reference) { row($0, source: source).id($0.reference) }
                    }
                    if lane.canExtend, let cursor = lane.range?.next {
                        Button("core.task.more") { act(.more, .init(source: source, cursor: cursor)) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.today.more")
                    }
                }
            }
            .daybookScroll()
            .onChange(of: lane.occurrence) { _, occurrence in if let occurrence { proxy.scrollTo(occurrence) } }
        }
    }

    private func row(_ item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) -> some View {
        CorePlanExecutionRow(workspace: workspace, item: item, source: source, identifier: "core.today",
            onSelect: { act(.select, .init(item: item, source: source)) },
            onOpen: { act(.open, .init(item: item, source: source)) })
    }

    private func stateCounts(_ counts: [OccurrenceState: Int]) -> some View {
        let open = counts[.pending, default: 0] + counts[.inProgress, default: 0]
        return Text("core.today.counts \(open) \(counts[.completed, default: 0]) \(counts[.skipped, default: 0]) \(counts[.cancelled, default: 0])")
            .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            .accessibilityIdentifier("core.today.counts")
    }

    private func observeDayBoundary() async {
        while !Task.isCancelled, workspace.tasks.documentEditingAvailable {
            workspace.observeToday()
            guard let seconds = try? lane.timeUntilNextDay() else { return }
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
        }
    }

    private func wakeClock(force: Bool = false) {
        // 端口退役后也推进任务标识，以取消仍在等待的边界计时。
        workspace.observeToday(force: force)
        clockSignal = UUID()
    }

    private func act(_ operation: CoreTodayOperation, _ input: CoreTodayInput) {
        workspace.invokeToday(operation, input: input)
    }
}

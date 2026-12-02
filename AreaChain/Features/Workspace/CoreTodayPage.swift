import AppKit
import ApplicationCore
import Domain
import SwiftUI

struct CoreTodayPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    private var lane: CorePlanBrowseSession { workspace.tasks.today }
    private var previews: CoreTodayPreviews { workspace.tasks.todayPreviews }

    var body: some View {
        let source = workspace.todaySource
        let rows = lane.dayRows()
        let kinds = CoreTodayPreviewKind.allCases.filter { workspace.todayPreviewAvailable($0) }
        DaybookPage(minWidth: 0, minHeight: 0) {
            if let context = lane.context, lane.hasCurrentDate(context) {
                Text(verbatim: CorePlanDateLabel.text(CoreRecordDates.key(context.day), template: "yMMMdEEE", locale: locale)
                     + " · " + context.zone.identifier)
                    .font(DaybookType.subtitle).accessibilityIdentifier("core.today.day")
            }
            CoreTaskFilterBar(workspace: workspace)
            chips(kinds)
            feedback
            list(rows.scheduled, unresolved: rows.unresolved, kinds: kinds, source: source)
        }
        .workspaceHeader(actions: [
            .init(id: "today.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") {
                act(.refresh, .init(source: lane.context == nil ? nil : source))
            }
        ])
        .modifier(CorePlanClockObservation(tasks: workspace.tasks, nextChange: previews.upcoming.nextChange, observe: { force in
            workspace.observeToday(force: force)
            workspace.observeTodayPreviews(force: force)
        }))
        .onDisappear { previews.suspend(from: source.tab) }
        .quadrantKeys(ids: keyOrder(kinds, main: rows.scheduled + rows.unresolved),
            focusedID: Binding(get: { focusedKey }, set: { select($0, source: source) }),
            onToggle: { actOnFocus(.complete, source: source) },
            onInspect: { actOnFocus(.open, source: source) }, requiresHost: true)
        .accessibilityIdentifier("core.today.page")
    }

    private func chips(_ kinds: [CoreTodayPreviewKind]) -> some View {
        HStack(spacing: DaybookSpacing.sm) {
            ForEach(kinds, id: \.self) { kind in
                let expanded = previews.expanded.contains(kind), source = workspace.todayPreviewSource(kind)
                let key = "core.today." + kind.rawValue
                DaybookChip(isSelected: expanded, action: {
                    workspace.invokeTodayPreview(kind, expanded ? .collapse : .show, input: .init(source: source))
                }) {
                    HStack(spacing: DaybookSpacing.xs) {
                        Text(LocalizedStringKey(key))
                        if expanded, previewComplete(kind) { DaybookCount(count: previews.rows(in: kind).count) }
                    }
                }
                .accessibilityLabel(Text(LocalizedStringKey(key)))
                .accessibilityIdentifier(key + ".chip")
            }
        }
    }

    private func previewComplete(_ kind: CoreTodayPreviewKind) -> Bool {
        kind == .yesterday ? previews.yesterday.isComplete : previews.upcoming.complete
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
                      kinds: [CoreTodayPreviewKind], source: CorePlanBrowseSource) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    ForEach(kinds.filter { previews.expanded.contains($0) }, id: \.self) { kind in
                        CoreTodayPreviewSection(workspace: workspace, kind: kind)
                    }
                    if let counts = lane.todayScheduleCounts {
                        if scheduled.isEmpty, unresolved.isEmpty {
                            DaybookEmptyState(title: workspace.tasks.taskFilters.value(for: .today).isActive ?
                                "core.task.filter.empty" : "core.task.list.empty", compact: true, alignment: .leading)
                                .accessibilityIdentifier("core.today.empty")
                        } else if !scheduled.isEmpty {
                            stateCounts(counts)
                        }
                    }
                    ForEach(scheduled, id: \.reference) { row($0, source: source).id(CoreTodayRowKey(reference: $0.reference)) }
                    if !unresolved.isEmpty {
                        DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
                        ForEach(unresolved, id: \.reference) { row($0, source: source).id(CoreTodayRowKey(reference: $0.reference)) }
                    }
                    if lane.canExtend, let cursor = lane.range?.next {
                        Button("core.task.more") { act(.more, .init(source: source, cursor: cursor)) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.today.more")
                    }
                }
            }
            .daybookScroll()
            .onChange(of: focusedKey, initial: true) { _, key in if let key { proxy.scrollTo(key) } }
        }
    }

    private var focusedKey: CoreTodayRowKey? {
        if let kind = previews.focused {
            guard let ref = previews.occurrence(in: kind), previews.item(ref, in: kind) != nil else { return nil }
            return .init(kind: kind, reference: ref)
        }
        guard let ref = lane.occurrence, lane.item(ref) != nil else { return nil }
        return .init(reference: ref)
    }

    private func keyOrder(_ kinds: [CoreTodayPreviewKind], main: [TaskRecurrencePlanItem]) -> [CoreTodayRowKey] {
        kinds.filter { previews.expanded.contains($0) }.flatMap { kind in
            previews.rows(in: kind).map { .init(kind: kind, reference: $0.reference) }
        } + main.map { .init(reference: $0.reference) }
    }

    private func select(_ key: CoreTodayRowKey?, source: CorePlanBrowseSource) {
        if let key {
            if let kind = key.kind, let item = previews.item(key.reference, in: kind) {
                workspace.invokeTodayPreview(kind, .select, input: .init(item: item, source: workspace.todayPreviewSource(kind)))
            } else if key.kind == nil, let item = lane.item(key.reference) {
                act(.select, .init(item: item, source: source))
            }
        } else if let kind = previews.focused {
            workspace.invokeTodayPreview(kind, .clearSelection, input: .init(source: workspace.todayPreviewSource(kind)))
        } else { act(.clearSelection, .init(source: source)) }
    }

    private func actOnFocus(_ operation: CoreTodayPreviewOperation, source: CorePlanBrowseSource) {
        if let kind = previews.focused {
            workspace.invokeTodayPreview(kind, operation, input: .init(source: workspace.todayPreviewSource(kind)))
        } else {
            act(operation == .complete ? .complete : .open, .init(source: source))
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

    private func act(_ operation: CoreTodayOperation, _ input: CoreTodayInput) {
        workspace.invokeToday(operation, input: input)
    }
}

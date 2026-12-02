import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreTodayRowKey: Hashable {
    var kind: CoreTodayPreviewKind?
    let reference: OccurrenceRef
}

struct CoreTodayPreviewSection: View {
    let workspace: CoreWorkspaceSession
    let kind: CoreTodayPreviewKind
    @Environment(\.locale) private var locale
    private var previews: CoreTodayPreviews { workspace.tasks.todayPreviews }
    private var prefix: String { "core.today." + kind.rawValue }
    private var title: LocalizedStringKey { .init(prefix) }

    var body: some View {
        let source = workspace.todayPreviewSource(kind)
        let rows = previews.rows(in: kind)
        DaybookSectionHeader(title: title, icon: kind == .yesterday ? "clock.arrow.circlepath" : "calendar.badge.clock")
        if let description { Text(verbatim: description).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary) }
        HStack {
            if let message {
                Text(LocalizedStringKey(message)).font(DaybookType.caption).accessibilityIdentifier(prefix + ".status")
            }
            Spacer(minLength: 0)
            Button("core.task.refresh") { act(.refresh, source: source) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(prefix + ".refresh")
        }
        if isComplete, rows.isEmpty {
            DaybookEmptyState(title: workspace.tasks.taskFilters.value(for: .today).isActive ?
                "core.task.filter.empty" : "core.task.list.empty", compact: true, alignment: .leading)
        }
        occurrences(rows, source: source)
        if let cursor = previews.cursor(in: kind) {
            Button("core.task.more") { act(.more, source: source, cursor: cursor) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(prefix + ".more")
        }
    }

    @ViewBuilder private func occurrences(_ rows: [TaskRecurrencePlanItem], source: CorePlanBrowseSource) -> some View {
        if kind == .yesterday {
            let day = previews.yesterday.dayRows()
            ForEach(day.scheduled, id: \.reference) {
                row($0, source: source).id(CoreTodayRowKey(kind: kind, reference: $0.reference))
            }
            if !day.unresolved.isEmpty {
                DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
                ForEach(day.unresolved, id: \.reference) {
                    row($0, source: source).id(CoreTodayRowKey(kind: kind, reference: $0.reference))
                }
            }
        } else if !rows.isEmpty {
            ForEach(previews.upcoming.rows, id: \.item.reference) { value in
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    row(value.item, source: source)
                    CoreTaskAttentionReasons(row: value, lane: .upcoming)
                }
                .id(CoreTodayRowKey(kind: kind, reference: value.item.reference))
            }
        }
    }

    private var isComplete: Bool { kind == .yesterday ? previews.yesterday.isComplete : previews.upcoming.complete }

    private var message: String? {
        let error = kind == .yesterday ? previews.yesterday.messageKey : previews.upcoming.messageKey
        if let error { return error }
        if isComplete { return nil }
        return previews.cursor(in: kind) == nil ? "core.calendar.loading" : "core.task.recurrence.incomplete"
    }

    private var description: String? {
        switch kind {
        case .yesterday:
            guard let context = previews.yesterday.context, previews.yesterday.hasCurrentDate(context) else { return nil }
            return date(context.day) + " · " + context.zone.identifier
        case .upcoming:
            guard let query = previews.upcoming.query, previews.upcoming.currentEnvironment,
                  let last = try? query.upcomingEnd.previousDay() else { return nil }
            return L10n.format("core.pending.window %@ %@", locale: locale, date(query.today), date(last))
        }
    }

    private func date(_ value: CivilDate) -> String {
        CorePlanDateLabel.text(CoreRecordDates.key(value), template: "yMMMd", locale: locale)
    }

    private func row(_ item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) -> some View {
        CorePlanExecutionRow(workspace: workspace, item: item, source: source, identifier: prefix,
            onSelect: { act(.select, source: source, item: item) },
            onOpen: { act(.open, source: source, item: item) })
    }

    private func act(_ operation: CoreTodayPreviewOperation, source: CorePlanBrowseSource,
                     item: TaskRecurrencePlanItem? = nil, cursor: CoreTodayPreviewCursor? = nil) {
        workspace.invokeTodayPreview(kind, operation, input: .init(item: item, source: source, cursor: cursor))
    }
}

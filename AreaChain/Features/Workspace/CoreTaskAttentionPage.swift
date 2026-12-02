import ApplicationCore
import Domain
import SwiftUI

struct CoreTaskAttentionPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    private var session: CoreTaskAttentionSession { workspace.tasks.attention }

    var body: some View {
        let source = workspace.attentionSource
        let rows = session.currentEnvironment && session.messageKey == nil ? session.rows : []
        DaybookPage(minWidth: 0, minHeight: 0) {
            filters(source)
            context
            feedback
            list(rows, source: source)
        }
        .workspaceHeader(actions: [
            .init(id: "pending.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") {
                act(.refresh, .init(source: source))
            }
        ])
        .modifier(CorePlanClockObservation(tasks: workspace.tasks, nextChange: session.nextChange,
            observe: { workspace.observeAttention(force: $0) }))
        .onDisappear { session.stopReading(from: source.tab) }
        .quadrantKeys(ids: rows.map { $0.item.reference }, focusedID: Binding(get: { session.occurrence }, set: { selection in
            if let item = selection.flatMap(session.item) { act(.select, .init(item: item, source: source)) }
            else if selection == nil { act(.clearSelection, .init(source: source)) }
        }), onToggle: { act(.complete, .init(source: source)) }, onInspect: { act(.open, .init(source: source)) }, requiresHost: true)
        .accessibilityIdentifier("core.pending.page")
    }

    private func filters(_ source: CorePlanBrowseSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSegmentedControl(selection: Binding(get: { session.scope.lane }, set: {
                act(.filters, .init(filter: $0, source: source))
            }), options: TaskAttentionLane.allCases.map {
                DaybookSegmentOption($0, String.LocalizationValue("core.pending." + $0.rawValue))
            })
            .accessibilityIdentifier("core.pending.scope")
            if session.scope.lane == .upcoming {
                let options = Set([1, 7, 14, 30, session.scope.upcomingDays]).sorted()
                DaybookSegmentedControl(selection: Binding(get: { session.scope.upcomingDays }, set: {
                    act(.filters, .init(days: $0, source: source))
                }), options: options.map { days in
                    DaybookSegmentOption(days, "core.pending.days \(days)")
                })
                .accessibilityIdentifier("core.pending.days")
            }
        }
    }

    @ViewBuilder private var context: some View {
        if let query = session.query, session.currentEnvironment {
            let zone = TimeZone(identifier: query.zone.identifier) ?? .gmt
            let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: zone)
            let clock = query.observedAt.value.formatted(style)
            Text("core.pending.observed \(clock) \(query.zone.identifier)").font(DaybookType.caption)
            if query.lane == .upcoming, let last = try? query.upcomingEnd.previousDay() {
                Text("core.pending.window \(date(query.today)) \(date(last))").font(DaybookType.caption)
                Text("core.pending.nearestFirst").font(DaybookType.caption)
            } else {
                Text("core.pending.latestFirst").font(DaybookType.caption)
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if let message = session.messageKey {
            Text(LocalizedStringKey(message)).font(DaybookType.caption).accessibilityIdentifier("core.pending.status")
        } else if !session.complete {
            Text(session.canExtend ? "core.task.recurrence.incomplete" : "core.calendar.loading")
                .font(DaybookType.caption).accessibilityIdentifier("core.pending.status")
        }
        if !["core.tasks.ready", "core.pending.ready"].contains(workspace.tasks.messageKey) {
            Text(verbatim: workspace.tasks.feedbackText(locale: locale)).font(DaybookType.caption)
        }
    }

    private func list(_ rows: [TaskAttentionRow], source: CorePlanBrowseSource) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    if session.complete, rows.isEmpty {
                        DaybookEmptyState(title: "core.pending.empty", compact: true, alignment: .leading)
                    } else if session.complete {
                        Text("core.pending.count \(rows.count)").font(DaybookType.caption)
                            .accessibilityIdentifier("core.pending.count")
                    }
                    ForEach(rows, id: \.item.reference) { row in
                        entry(row, source: source).id(row.item.reference)
                    }
                    if session.canExtend, let cursor = session.next {
                        Button("core.task.more") { act(.more, .init(source: source, cursor: cursor)) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.pending.more")
                    }
                }
            }
            .daybookScroll()
            .onChange(of: session.occurrence) { _, reference in if let reference { proxy.scrollTo(reference) } }
        }
    }

    private func entry(_ row: TaskAttentionRow, source: CorePlanBrowseSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            CorePlanExecutionRow(workspace: workspace, item: row.item, source: source, identifier: "core.pending",
                onSelect: { act(.select, .init(item: row.item, source: source)) },
                onOpen: { act(.open, .init(item: row.item, source: source)) })
            if row.match.plan {
                Text(session.scope.lane == .upcoming ? "core.pending.futurePlan" : "core.pending.plan-passed")
                    .font(DaybookType.caption)
            }
            if row.match.deadline {
                Text(session.scope.lane == .upcoming ? "core.pending.futureDeadline" : "core.pending.deadline-overdue")
                    .font(DaybookType.caption)
                if case .recorded(let value) = row.item, let deadline = value.occurrence.timing.deadline {
                    Text(verbatim: CoreTaskTimingDisplay.deadline(deadline, locale: locale)).font(DaybookType.caption)
                }
            }
        }
    }

    private func date(_ day: CivilDate) -> String {
        CorePlanDateLabel.text(CoreRecordDates.key(day), template: "yMMMd", locale: locale)
    }

    private func act(_ operation: CoreAttentionOperation, _ input: CoreAttentionInput) {
        workspace.invokeAttention(operation, input: input)
    }
}

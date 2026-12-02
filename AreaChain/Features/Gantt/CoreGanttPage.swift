import ApplicationCore
import Domain
import SwiftUI

struct CoreGanttPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    @State private var sortExpanded = false
    private var lane: CorePlanBrowseSession { workspace.tasks.gantt }

    var body: some View {
        let source = workspace.ganttSource
        let rows = lane.monthRows()
        DaybookPage(minWidth: 0, minHeight: 0, fullWidth: true) {
            if let context = lane.context { period(context, source: source) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DaybookSpacing.sm) { controls(source: source) }
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) { controls(source: source) }
            }
            feedback
            if let timeline = lane.ganttTimeline {
                if lane.isComplete, rows.scheduled.isEmpty, rows.unresolved.isEmpty {
                    DaybookEmptyState(title: lane.range?.filter.isActive == true ? "core.task.filter.empty" : "gantt.empty",
                        systemImage: "calendar")
                } else {
                    month(timeline, scheduled: rows.scheduled, unresolved: rows.unresolved, source: source)
                }
            }
            if lane.canExtend, let cursor = lane.range?.next {
                Button("core.task.more") { act(.more, .init(source: source, cursor: cursor)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.gantt.more")
            }
        }
        .workspaceHeader(actions: [
            .init(id: "gantt.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") {
                act(.refresh, .init(source: source))
            }
        ])
        .task(id: workspace.navigation.tabGeneration) { loadIfNeeded() }
        .onChange(of: workspace.tasks.documentPortGeneration) { _, _ in loadIfNeeded() }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in lane.refreshToday() }
        .quadrantKeys(ids: (rows.scheduled + rows.unresolved).map(\.reference),
            focusedID: Binding(get: { lane.occurrence }, set: { selection in
                if let item = selection.flatMap(lane.item) { act(.select, .init(item: item, source: source)) }
                else if selection == nil { act(.clearSelection, .init(source: source)) }
            }), onToggle: { act(.complete, .init(source: source)) }, onInspect: { act(.open, .init(source: source)) }, requiresHost: true)
        .accessibilityIdentifier("core.gantt.page")
    }

    @ViewBuilder private func controls(source: CorePlanBrowseSource) -> some View {
        CoreTaskFilterBar(workspace: workspace)
        if workspace.ganttSortAvailable { orderMenu(source: source) }
    }

    private func orderMenu(source: CorePlanBrowseSource) -> some View {
        let orders = workspace.supportsGanttPriority ? TaskPlanRangeOrder.allCases : [.stable]
        return BoardFilterDropdownButton(icon: "arrow.up.arrow.down", title: orderTitle(lane.order), active: lane.order != .stable,
            isExpanded: $sortExpanded, allOption: nil, items: orders.map { order in
                .init(id: order.rawValue, title: orderTitle(order), isSelected: order == lane.order) {
                    act(.sort, .init(source: source, order: order))
                }
            })
            .accessibilityIdentifier("core.gantt.sort")
    }

    private func orderTitle(_ order: TaskPlanRangeOrder) -> String {
        L10n.string(String.LocalizationValue("core.gantt.sort." + order.rawValue), locale: locale)
    }

    private func period(_ context: CorePlanBrowseSession.Context, source: CorePlanBrowseSource) -> some View {
        let month = CorePlanDateLabel.text(CoreRecordDates.key(context.day), template: "yMMMM", locale: locale)
        let showsCurrent = lane.today.map { $0.year != context.day.year || $0.month != context.day.month } ?? false
        return DaybookPeriodBar(title: month + " · " + context.zone.identifier,
            onPrev: { act(.previous, .init(source: source)) }, onNext: { act(.next, .init(source: source)) },
            onToday: showsCurrent ? { act(.current, .init(source: source)) } : nil,
            prevLabel: "core.gantt.previous", nextLabel: "core.gantt.next",
            todayLabel: "gantt.currentMonth")
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("core.gantt.month")
    }

    @ViewBuilder private var feedback: some View {
        if let error = lane.messageKey {
            Text(LocalizedStringKey(error)).font(DaybookType.caption).accessibilityIdentifier("core.gantt.status")
        } else if !lane.isComplete {
            Text(lane.canExtend ? continuationStatus : "core.calendar.loading")
                .font(DaybookType.caption).accessibilityIdentifier("core.gantt.status")
        }
        if !["core.tasks.ready", "core.gantt.ready"].contains(workspace.tasks.messageKey),
           workspace.tasks.messageKey != lane.messageKey {
            Text(verbatim: workspace.tasks.feedbackText(locale: locale)).font(DaybookType.caption)
        }
    }

    private var continuationStatus: LocalizedStringKey {
        if lane.order == .priority, lane.rows.isEmpty { return "core.gantt.sort.more" }
        return "core.task.recurrence.incomplete"
    }

    private func month(_ timeline: CoreGanttTimeline, scheduled: [TaskRecurrencePlanItem], unresolved: [TaskRecurrencePlanItem],
                       source: CorePlanBrowseSource) -> some View {
        GeometryReader { geometry in
            let metrics = GanttRowMetrics.resolve(availableWidth: geometry.size.width, dayCount: timeline.days.count,
                preferredTitleWidth: DaybookMetrics.WeekBoard.minimumColumnWidth)
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: DaybookSpacing.xs, pinnedViews: [.sectionHeaders]) {
                        if !scheduled.isEmpty {
                            Section {
                                ForEach(scheduled, id: \.reference) { item in
                                    chartRow(item, placement: timeline.placements[item.reference], metrics: metrics,
                                        dayCount: timeline.days.count, source: source).id(item.reference)
                                }
                            } header: { dayHeader(timeline.days, metrics: metrics) }
                        }
                        if !unresolved.isEmpty {
                            DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
                                .accessibilityIdentifier("core.gantt.unresolved")
                            ForEach(unresolved, id: \.reference) { item in
                                row(item, source: source).frame(width: metrics.titleWidth).id(item.reference)
                            }
                        }
                    }
                }
                .daybookScroll()
                .onChange(of: lane.occurrence) { _, reference in if let reference { proxy.scrollTo(reference) } }
            }
        }
    }

    private func dayHeader(_ days: [CivilDate], metrics: GanttRowMetrics.Resolved) -> some View {
        HStack(spacing: 0) {
            Text("core.gantt.executions").font(DaybookType.caption.weight(.semibold))
                .padding(.leading, DaybookSpacing.sm).frame(width: metrics.titleWidth, alignment: .leading)
            ForEach(days, id: \.self) { day in
                let key = CoreRecordDates.key(day)
                Text(day.day.formatted(.number.locale(locale))).font(DaybookType.micro)
                    .foregroundStyle(day == lane.today ? DaybookPalette.accent.base : DaybookPalette.text.secondary)
                    .frame(width: metrics.dayWidth, height: DaybookMetrics.rowHeight)
                    .accessibilityLabel(Text(CorePlanDateLabel.text(key, template: "yMMMMdEEEE", locale: locale)))
            }
        }
        .daybookSurface(.card)
    }

    private func chartRow(_ item: TaskRecurrencePlanItem, placement: CoreGanttTimeline.Placement?,
                          metrics: GanttRowMetrics.Resolved, dayCount: Int, source: CorePlanBrowseSource) -> some View {
        HStack(spacing: 0) {
            row(item, source: source).frame(width: metrics.titleWidth)
            Button { act(.select, .init(item: item, source: source)) } label: {
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(0..<dayCount, id: \.self) { _ in
                            Rectangle().fill(DaybookPalette.border.faint).frame(width: DaybookMetrics.Stroke.hairline)
                                .frame(width: metrics.dayWidth, height: metrics.height, alignment: .leading)
                        }
                    }
                    if let placement {
                        ForEach(placement.columns, id: \.self) { span in
                            mark(placement.kind, columns: span, dayWidth: metrics.dayWidth,
                                active: CorePlanBrowseSession.isOpen(item))
                        }
                    }
                }
                .contentShape(Rectangle())
                .accessibilityLabel(Text(verbatim: item.definition.title))
            }
            .buttonStyle(.plain) // control: 图表日列保留原生点击和焦点，不增加内边距。
            .accessibilityIdentifier("core.gantt.select-chart")
        }
    }

    @ViewBuilder private func mark(_ kind: CoreGanttTimeline.Kind, columns: Range<Int>, dayWidth: CGFloat,
                                  active: Bool) -> some View {
        let color = active ? DaybookPalette.accent.base : DaybookPalette.text.tertiary
        let start = CGFloat(columns.lowerBound) * dayWidth
        switch kind {
        case .interval:
            RoundedRectangle(cornerRadius: DaybookRadius.xs).fill(color)
                .frame(width: CGFloat(columns.count) * dayWidth - DaybookSpacing.xxs, height: DaybookSpacing.sm)
                .offset(x: start + DaybookSpacing.xxs)
        case .point:
            RoundedRectangle(cornerRadius: DaybookRadius.full).fill(color)
                .frame(width: DaybookSpacing.sm, height: DaybookSpacing.sm)
                .offset(x: start + (dayWidth - DaybookSpacing.sm) / 2)
        }
    }

    private func row(_ item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) -> some View {
        CorePlanExecutionRow(workspace: workspace, item: item, source: source, identifier: "core.gantt",
            onSelect: { act(.select, .init(item: item, source: source)) },
            onOpen: { act(.open, .init(item: item, source: source)) }, showsDeadline: true)
    }

    private func loadIfNeeded() {
        if lane.range == nil, !lane.hasCurrentRead, lane.messageKey == nil { act(.show) }
    }

    private func act(_ operation: CoreGanttOperation, _ input: CoreGanttInput = .init()) {
        workspace.invokeGantt(operation, input: input)
    }
}

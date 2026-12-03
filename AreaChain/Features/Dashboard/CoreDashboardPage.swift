import ApplicationCore
import Domain
import SwiftUI

struct CoreDashboardPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    private var session: CoreDashboardSession { workspace.dashboard }

    var body: some View {
        let source = workspace.dashboardSource
        DaybookPage(title: "tab.dashboard", systemImage: "rectangle.grid.1x2", minWidth: 0, minHeight: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.lg) {
                    zones(source)
                    if let message = session.messageKey {
                        Text(LocalizedStringKey(message)).font(DaybookType.caption)
                            .accessibilityIdentifier("core.dashboard.status")
                    }
                    if session.isReading {
                        Text("core.dashboard.loading").font(DaybookType.caption)
                            .accessibilityIdentifier("core.dashboard.loading")
                    }
                    if let snapshot = session.currentSnapshot(in: workspace) {
                        if let drill = session.drill {
                            detail(snapshot, drill: drill, source: source)
                        } else {
                            summary(snapshot, source: source)
                            trend(snapshot, source: source)
                            CoreDashboardHeatmap(snapshot: snapshot) { day in select(.completion(day), source: source) }
                                .disabled(session.isReading)
                            completions(snapshot, source: source)
                            distribution(snapshot, source: source)
                            if workspace.attentionAvailable { pending(snapshot) }
                            recent(snapshot, source: source)
                        }
                    }
                    if !["core.dashboard.loading", "core.dashboard.ready", "core.tasks.ready", session.messageKey].contains(
                        workspace.tasks.messageKey
                    ) {
                        Text(verbatim: workspace.tasks.feedbackText(locale: locale)).font(DaybookType.caption)
                            .accessibilityIdentifier("core.dashboard.feedback")
                    }
                }
                .padding(.bottom, DaybookSpacing.lg)
            }
            .daybookScroll()
        }
        .workspaceHeader(actions: [
            .init(id: "dashboard.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") {
                workspace.invokeDashboard(.refresh, input: .init(source: source))
            }
        ])
        .modifier(CorePlanClockObservation(tasks: workspace.tasks, boundaryDelay: workspace.dashboardClockDelay,
            boundaryKey: session.zone?.identifier, observe: {
            session.observe(workspace, force: $0)
        }))
        .onChange(of: workspace.records.documentPortGeneration) { _, _ in workspace.dashboardSourceChanged() }
        .onChange(of: workspace.tags?.portGeneration) { _, _ in workspace.dashboardSourceChanged() }
        .onDisappear { session.suspend(from: source.tab) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.dashboard.page")
    }

    private func zones(_ source: CoreDashboardSource) -> some View {
        HStack(spacing: DaybookSpacing.sm) {
            DaybookChip(isSelected: session.zone == nil, action: {
                workspace.invokeDashboard(.show, input: .init(source: source, zone: "system"))
            }) { Text("core.dashboard.systemZone") }
            .accessibilityIdentifier("core.dashboard.zone.system")
            DaybookChip(isSelected: session.zone?.identifier == "UTC", action: {
                workspace.invokeDashboard(.show, input: .init(source: source, zone: "UTC"))
            }) { Text(verbatim: "UTC") }
            .accessibilityIdentifier("core.dashboard.zone.utc")
            if let query = session.currentSnapshot(in: workspace)?.anchor.query {
                Text(verbatim: date(query.today, template: "yMMMd") + " · " + query.zone.identifier)
                    .font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .accessibilityIdentifier("core.dashboard.date")
            }
        }
    }

    private func summary(_ snapshot: ApplicationCore.DashboardSnapshot, source: CoreDashboardSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookSectionHeader(title: "core.dashboard.today", icon: "checklist")
            planCounts(snapshot, scope: .day(snapshot.anchor.query.today), prefix: "today", source: source)
            DaybookSectionHeader(title: "core.dashboard.children", icon: "arrow.turn.down.right")
            planCounts(snapshot, scope: .childrenToday, prefix: "children", source: source)
        }
    }

    private func planCounts(_ snapshot: ApplicationCore.DashboardSnapshot, scope: DashboardPlanScope,
                            prefix: String, source: CoreDashboardSource) -> some View {
        let planned = snapshot.count(.plan(scope, .planned))
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: DaybookMetrics.Heatmap.cell * 9),
                                             spacing: DaybookSpacing.sm, alignment: .topLeading)], alignment: .leading) {
            ForEach(DashboardPlanCategory.allCases, id: \.self) { category in
                let metric = DashboardMetric.plan(scope, category)
                let count = snapshot.count(metric)
                let displayed = category == .completed || category == .processed ? ratio(count, planned: planned) : number(count)
                metricButton(metric, value: displayed, key: category.labelKey, id: prefix + "." + category.rawValue, source: source)
            }
        }
    }

    private func trend(_ snapshot: ApplicationCore.DashboardSnapshot, source: CoreDashboardSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "core.dashboard.trend", icon: "chart.bar")
            let total = snapshot.count(.plan(.trend, .planned))
            let completed = snapshot.count(.plan(.trend, .completed))
            metricButton(.plan(.trend, .completed), value: ratio(completed, planned: total), key: "core.dashboard.trend.total",
                id: "trend.total", source: source)
            metricButton(.plan(.trend, .planned), value: number(total), key: "core.dashboard.state.planned",
                id: "trend.planned", source: source)
            HStack(alignment: .top, spacing: DaybookSpacing.xs) {
                ForEach(snapshot.anchor.query.trendDays, id: \.self) { day in
                    let scope = DashboardPlanScope.day(day), label = date(day, template: "Md")
                    let plan = snapshot.count(.plan(scope, .planned))
                    let count = snapshot.count(.plan(scope, .completed))
                    Button {
                        select(.plan(scope, .completed), source: source)
                    } label: {
                        VStack(spacing: DaybookSpacing.xs) {
                            RoundedRectangle(cornerRadius: DaybookRadius.full).fill(DaybookPalette.fill.hover)
                                .overlay(alignment: .leading) {
                                    if plan > 0 {
                                        GeometryReader { geometry in
                                            RoundedRectangle(cornerRadius: DaybookRadius.full).fill(DaybookPalette.accent.base)
                                                .frame(width: geometry.size.width * CGFloat(count) / CGFloat(plan))
                                        }
                                    }
                                }
                                .frame(height: DaybookSpacing.xs)
                            Text(verbatim: label).font(DaybookType.caption)
                            Text(verbatim: plan > 0 ? number(count) + "/" + number(plan) : "–")
                                .font(DaybookType.badge.monospacedDigit())
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityLabel(Text(verbatim: label + " · " + ratio(count, planned: plan)))
                    .accessibilityIdentifier("core.dashboard.trend." + CoreRecordDates.key(day))
                    .disabled(session.isReading)
                }
            }
        }
    }

    private func completions(_ snapshot: ApplicationCore.DashboardSnapshot, source: CoreDashboardSource) -> some View {
        HStack(alignment: .top, spacing: DaybookSpacing.md) {
            metricButton(.completion(nil), value: number(snapshot.count(.completion(nil))), key: "core.dashboard.completion.total",
                id: "completion.total", source: source)
            metricButton(.unknownCompletion, value: number(snapshot.count(.unknownCompletion)), key: "core.dashboard.completion.unknown",
                id: "completion.unknown", source: source)
        }
    }

    private func pending(_ snapshot: ApplicationCore.DashboardSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "core.dashboard.attention", icon: "clock")
            ForEach(snapshot.attention, id: \.lane) { entry in
                let key = LocalizedStringKey("core.pending." + entry.lane.rawValue)
                HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
                    Button(key) { workspace.invokeAttention(.filters, input: .init(filter: entry.lane, days: 7)) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                        .accessibilityIdentifier("core.dashboard.attention." + entry.lane.rawValue)
                    Text(verbatim: entry.titles.joined(separator: " · ")).font(DaybookType.caption)
                        .lineLimit(2)
                    if entry.hasContinuation {
                        Text("core.dashboard.attention.more").font(DaybookType.caption)
                    } else if entry.titles.isEmpty {
                        Text("core.dashboard.empty").font(DaybookType.caption)
                    }
                }
                .foregroundStyle(DaybookPalette.text.secondary)
            }
        }
    }

    private func recent(_ snapshot: ApplicationCore.DashboardSnapshot, source: CoreDashboardSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "core.dashboard.recent", icon: "tray")
            HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                ForEach(workspace.dashboardContentKinds, id: \.self) { kind in
                    metricButton(.recent(kind), value: number(snapshot.count(.recent(kind))), key: kind.labelKey,
                        id: "recent." + kind.rawValue, source: source)
                }
            }
            let entries = snapshot.recent.filter { workspace.dashboardContentKinds.contains($0.kind) }
            if workspace.dashboardContentKinds.allSatisfy({ snapshot.count(.recent($0)) == 0 }) {
                Text("core.dashboard.empty").font(DaybookType.caption)
            }
            ForEach(entries, id: \.revision.object) { entry in row(.recent(entry), source: source) }
        }
    }

    private func detail(_ snapshot: ApplicationCore.DashboardSnapshot, drill: DashboardDrill, source: CoreDashboardSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                Button("core.dashboard.back") { workspace.invokeDashboard(.back, input: .init(source: source)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.dashboard.drill.back")
                Text(verbatim: drillLabel(drill.metric) + " · " + number(snapshot.count(drill.metric)))
                    .font(DaybookType.headline)
                    .accessibilityIdentifier("core.dashboard.drill.title")
            }
            if session.rows.isEmpty && !session.isReading {
                Text(session.next == nil ? "core.dashboard.empty" : "core.dashboard.partialPage").font(DaybookType.caption)
                    .accessibilityIdentifier("core.dashboard.drill.empty")
            }
            ForEach(session.rows, id: \.identity) { entry in
                if case .tag(let tag) = entry {
                    HStack {
                        row(entry, source: source)
                        tagCounts(tag, snapshot: snapshot, source: source)
                    }
                } else { row(entry, source: source) }
            }
            if session.next != nil {
                Button("core.task.more") { workspace.invokeDashboard(.more, input: .init(source: source)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.dashboard.drill.more")
                    .disabled(session.isReading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.dashboard.drill")
    }

    private func row(_ value: DashboardRow, source: CoreDashboardSource) -> some View {
        Button {
            workspace.invokeDashboard(.open, input: .init(source: source, row: value))
        } label: {
            HStack(spacing: DaybookSpacing.sm) {
                Text(verbatim: value.title ?? local("content.untitled")).font(DaybookType.body)
                if case .recent(let entry) = value, let query = session.snapshot?.anchor.query,
                   let day = try? DashboardQuery.day(at: entry.createdAt, in: query.zone) {
                    Text(verbatim: local(entry.kind.labelKey) + " · " + date(day, template: "yMMMd"))
                        .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
                if case .execution(let item) = value, let context = executionContext(item) {
                    Text(verbatim: context)
                        .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
            }
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier("core.dashboard.row." + value.identity.accessibilityKey)
        .disabled(session.isReading)
    }

    private func executionContext(_ item: TaskRecurrencePlanItem) -> String? {
        if case .completion? = session.drill?.metric, case .recorded(let value) = item,
           case .known(let time) = value.occurrence.effectiveState.completion?.occurredAt,
           let zone = session.drill?.anchor.query.zone, let day = try? DashboardQuery.day(at: time, in: zone) {
            return date(day, template: "yMMMd")
        }
        switch item {
        case .derived: return local("core.dashboard.derived")
        case .recorded(let value):
            if case .unresolved = item.plan { return local("core.dashboard.state.unresolved") }
            return local("core.dashboard.state." + value.occurrence.effectiveState.state.rawValue)
        }
    }

    private func metricButton(_ metric: DashboardMetric, value: String, key: String, id: String, source: CoreDashboardSource) -> some View {
        Button {
            select(metric, source: source)
        } label: {
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Text(verbatim: value).font(DaybookType.headline.monospacedDigit())
                Text(LocalizedStringKey(key)).font(DaybookType.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier("core.dashboard.metric." + id)
        .disabled(session.isReading)
    }

    private func select(_ metric: DashboardMetric, source: CoreDashboardSource) {
        workspace.invokeDashboard(.drill, input: .init(source: source, metric: metric))
    }

    private func drillLabel(_ metric: DashboardMetric) -> String {
        switch metric {
        case .plan(let scope, let category):
            let range = switch scope {
            case .trend: local("core.dashboard.trend")
            case .childrenToday: local("core.dashboard.children")
            case .day(let day): date(day, template: "yMMMd")
            }
            return range + " · " + local(category.labelKey)
        case .completion(nil): return local("core.dashboard.completion.total")
        case .completion(let day?): return local("core.dashboard.completion.title") + " · " + date(day, template: "yMMMd")
        case .unknownCompletion: return local("core.dashboard.completion.unknown")
        case .recent(let kind): return local("core.dashboard.recent") + " · " + local(kind.labelKey)
        case .distribution(.tag(let object, let category)):
            let tag = session.snapshot?.activeTags.first { $0.reference.object == object }
            return (tag?.name ?? local("tab.tags")) + " · " + local("core.dashboard.distribution.tag." + category.rawValue)
        case .distribution(let kind): return local(kind.labelKey)
        }
    }

    private func distribution(_ snapshot: ApplicationCore.DashboardSnapshot, source: CoreDashboardSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookSectionHeader(title: "core.dashboard.distribution.title", icon: "square.grid.2x2")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DaybookMetrics.Heatmap.cell * 9),
                                         spacing: DaybookSpacing.sm, alignment: .topLeading)], alignment: .leading) {
                ForEach([DashboardDistributionMetric.priority(nil)] + TaskPriority.allCases.map { .priority($0) }, id: \.self) { metric in
                    distributionCard(metric, snapshot: snapshot, source: source)
                }
                distributionCard(.futurePlan, snapshot: snapshot, source: source)
                distributionCard(.enabledRules, snapshot: snapshot, source: source)
            }
            if workspace.supportsDashboard(.distribution(.activeTags)) {
                DaybookSectionHeader(title: "core.dashboard.distribution.tags", icon: "tag")
                HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                    distributionCard(.matchingTags, snapshot: snapshot, source: source)
                    distributionCard(.activeTags, snapshot: snapshot, source: source)
                }
                ForEach(snapshot.matchingTags.prefix(4), id: \.reference.object) { tag in
                    HStack(spacing: DaybookSpacing.sm) {
                        Text(verbatim: tag.name).font(DaybookType.body)
                        tagCounts(tag, snapshot: snapshot, source: source)
                    }
                }
            } else {
                Text("core.dashboard.metricUnavailable").font(DaybookType.caption)
            }
        }
    }

    private func distributionCard(_ metric: DashboardDistributionMetric, snapshot: ApplicationCore.DashboardSnapshot,
                                  source: CoreDashboardSource) -> some View {
        let resolved = DashboardMetric.distribution(metric)
        return metricButton(resolved, value: number(snapshot.count(resolved)), key: metric.labelKey,
            id: metric.labelKey.replacingOccurrences(of: "core.dashboard.", with: ""), source: source)
    }

    private func tagCounts(_ tag: LibraryTag, snapshot: ApplicationCore.DashboardSnapshot, source: CoreDashboardSource) -> some View {
        ForEach([DashboardTagCategory.all, .completed], id: \.self) { category in
            let metric = DashboardMetric.distribution(.tag(tag.reference.object, category))
            let key = "core.dashboard.distribution.tag." + category.rawValue
            Button {
                select(metric, source: source)
            } label: {
                HStack(spacing: DaybookSpacing.xs) {
                    Text(LocalizedStringKey(key))
                    Text(verbatim: number(snapshot.count(metric))).monospacedDigit()
                }
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityLabel(Text(verbatim: tag.name + " · " + local(key) + " " + number(snapshot.count(metric))))
            .accessibilityIdentifier("core.dashboard.distribution.tag." + category.rawValue + "." + tag.reference.object.object.rawValue.uuidString)
            .disabled(session.isReading)
        }
    }

    private func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }
    private func ratio(_ count: Int, planned: Int) -> String {
        guard planned > 0 else { return local("core.dashboard.notApplicable") }
        let percent = (Double(count) / Double(planned)).formatted(.percent.precision(.fractionLength(0)).locale(locale))
        return number(count) + "/" + number(planned) + " · " + percent
    }
    private func local(_ key: String) -> String { L10n.string(String.LocalizationValue(key), locale: locale) }
    private func date(_ day: CivilDate, template: String) -> String {
        CorePlanDateLabel.text(CoreRecordDates.key(day), template: template, locale: locale)
    }
}

private extension DashboardPlanCategory {
    var labelKey: String { "core.dashboard.state." + rawValue }
}
private extension DashboardContentKind {
    var labelKey: String { "core.dashboard.recent." + rawValue }
}
private extension CoreDashboardIdentity {
    var accessibilityKey: String {
        switch self {
        case .execution(let reference): reference.occurrence.rawValue.uuidString
        case .object(let reference): reference.object.rawValue.uuidString
        }
    }
}

struct CoreDashboardBackButton: View {
    let workspace: CoreWorkspaceSession

    var body: some View {
        if let ticket = workspace.currentDashboardReturn {
            Button("core.dashboard.backToDrill") { workspace.invokeDashboard(.back, input: .init(returnID: ticket.id)) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier("core.dashboard.detail.back")
        }
    }
}

private extension DashboardDistributionMetric {
    var labelKey: String {
        let prefix = "core.dashboard.distribution."
        switch self {
        case .priority(let priority): return prefix + (priority?.rawValue ?? "open")
        case .futurePlan: return prefix + "future"
        case .enabledRules: return prefix + "rules"
        case .matchingTags: return prefix + "matchingTags"
        case .activeTags: return prefix + "activeTags"
        case .tag(_, let category): return prefix + "tag." + category.rawValue
        }
    }
}

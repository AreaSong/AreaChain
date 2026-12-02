import ApplicationCore
import Domain
import SwiftUI

struct CoreTaskCatalogView: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    private var tasks: CoreTaskSession { workspace.tasks }
    private var catalog: CoreTaskCatalogSession { tasks.taskCatalog }

    var body: some View {
        let source = workspace.taskCatalogSource
        let rows = catalog.items.filter { tasks.query.isEmpty || $0.definition.title.localizedStandardContains(tasks.query) }
        LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if tasks.recurrence.isAvailable, tasks.taskFilters.value(for: .allItems).reminders != .all {
                let range = L10n.string("core.task.recurrence.range", locale: locale)
                Text(verbatim: L10n.format("core.task.catalog.reminders.range %@", locale: locale, range))
                    .font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("core.task.catalog.reminders.range")
            }
            if let error = catalog.messageKey {
                Text(LocalizedStringKey(error)).font(DaybookType.caption).accessibilityIdentifier("core.task.catalog.status")
            } else if catalog.evidence == nil || catalog.isReading(in: workspace) {
                Text("core.task.catalog.loading").font(DaybookType.caption).accessibilityIdentifier("core.task.catalog.status")
            } else if catalog.next != nil {
                Text("core.task.recurrence.incomplete").font(DaybookType.caption).accessibilityIdentifier("core.task.catalog.status")
            } else if rows.isEmpty {
                DaybookEmptyState(title: emptyTitle, compact: true, alignment: .leading)
            }
            ForEach(rows, id: \.object) { row($0, source: source).id($0.object) }
        }
        .task(id: source.tab) {
            if catalog.evidence == nil, catalog.messageKey == nil, !catalog.isReading(in: workspace) {
                try? tasks.readTaskCatalog()
            }
        }
        .onDisappear {
            if !workspace.showsPlanLocation(.tab(.allItems)) || !tasks.usesTaskCatalog {
                catalog.suspend(from: source.tab, in: tasks)
            }
        }
    }

    private var emptyTitle: LocalizedStringKey {
        if !tasks.query.isEmpty { return "core.task.list.searchEmpty" }
        return tasks.listIsFiltered ? "core.task.filter.empty" : "core.task.catalog.empty"
    }

    @ViewBuilder private func row(_ item: TaskMixedListItem, source: CorePlanBrowseSource) -> some View {
        switch item {
        case .oneTime(let item):
            CoreTaskItemRow(session: tasks, item: item, navigation: workspace.navigation)
        case .repeating(let candidate, let state):
            HStack(spacing: DaybookSpacing.sm) {
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text(verbatim: candidate.definition.title).font(DaybookType.body)
                    HStack(spacing: DaybookSpacing.sm) {
                        Label("core.task.catalog.repeating", systemImage: "repeat")
                        Text(availability(state))
                        if candidate.definition.priority != .unmarked {
                            Text(LocalizedStringKey(candidate.definition.priority.labelKey))
                        }
                    }
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
                Spacer()
                Button("core.task.catalog.open") {
                    workspace.invokeTaskCatalog(.open, input: .init(candidate: candidate, source: source))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier("core.task.catalog.open")
                .accessibilityLabel(Text(L10n.format("core.task.catalog.open %@",
                    locale: locale, candidate.definition.title)))
            }
            .padding(DaybookSpacing.sm)
            .daybookSurface(.card)
        }
    }

    private func availability(_ value: TaskDefinition.Availability) -> LocalizedStringKey {
        switch value {
        case .active: "core.task.catalog.active"
        case .paused: "core.task.catalog.paused"
        case .ended: "core.task.catalog.ended"
        }
    }
}

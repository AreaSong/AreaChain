import ApplicationCore
import SwiftUI

struct CorePlanExecutionRow: View {
    let workspace: CoreWorkspaceSession
    let item: TaskRecurrencePlanItem
    let source: CorePlanBrowseSource
    let identifier: String
    let onSelect: () -> Void
    let onOpen: () -> Void
    var showsDeadline = false
    @Environment(\.locale) private var locale

    var body: some View {
        let selection = source.lane == .pending ? workspace.tasks.attention.occurrence : workspace.tasks.activePlanBrowse?.occurrence
        let selected = selection == item.reference
        HStack(spacing: DaybookSpacing.sm) {
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Button(action: onSelect) { Text(verbatim: item.definition.title) }
                    .buttonStyle(DaybookButtonStyle(selected ? .active : .quiet, size: .compact))
                    .accessibilityIdentifier(identifier + ".select-row")
                if let plan = CoreTaskTimingDisplay.plan(item.plan, locale: locale) {
                    Text(verbatim: plan).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
                if showsDeadline, case .recorded(let snapshot) = item, let deadline = snapshot.occurrence.timing.deadline {
                    Text(verbatim: CoreTaskTimingDisplay.deadline(deadline, locale: locale))
                        .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        .accessibilityIdentifier(identifier + ".deadline")
                }
                if case .recorded(let snapshot) = item, snapshot.occurrence.state != .pending {
                    Text(snapshot.occurrence.state.labelKey).font(DaybookType.caption)
                }
                CoreTaskStateControls(session: workspace.tasks, item: item, inRange: true,
                    navigation: workspace.navigation, browseSource: source)
            }
            Spacer(minLength: 0)
            Button("core.task.open", action: onOpen)
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(identifier + ".open-row")
        }
        .padding(DaybookSpacing.sm)
        .daybookSurface(.card, isSelected: selected)
    }
}

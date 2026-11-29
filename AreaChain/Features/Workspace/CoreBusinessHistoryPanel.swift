import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreBusinessHistoryPanel: View {
    @Environment(\.locale) private var locale
    let workspace: CoreWorkspaceSession
    let history: CoreBusinessHistorySession

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                Text("core.history.history").font(DaybookType.body.weight(.semibold))
                Spacer()
                DaybookIconButton(systemName: "xmark", label: "core.history.close", size: .inline) { history.isPresented = false }
            }
            if history.snapshot != nil {
                let visible = history.visibleEvents(locale: locale)
                if visible.isEmpty { Text("core.history.empty").font(DaybookType.caption) }
                else { events(visible) }
            }
            if let pending = history.pending, history.work == nil {
                HStack(spacing: DaybookSpacing.sm) {
                    recovery(.resolve, reference: pending.reference)
                    recovery(.retry, reference: pending.reference)
                }
            }
        }
        .padding(DaybookSpacing.page)
        .frame(width: DaybookMetrics.Window.popoverWidth, alignment: .leading)
        .background(DaybookPalette.fill.surface, in: RoundedRectangle(cornerRadius: DaybookRadius.panel))
        .daybookElevation(.panel)
        .accessibilityIdentifier("core.history.panel")
    }

    private func events(_ values: [BusinessHistoryEvent]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                ForEach(values) { event in
                    VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                        Text(verbatim: CoreBusinessHistorySession.effectTitle(event.kind, locale: locale)).font(DaybookType.caption)
                        if let previous = event.previousTitle, let title = event.title {
                            Text(verbatim: previous + " → " + title)
                                .font(DaybookType.body).foregroundStyle(DaybookPalette.text.secondary)
                        }
                        if let previous = event.previousState, let state = event.state {
                            if let title = event.title { Text(verbatim: title).font(DaybookType.body) }
                            let source = L10n.string(String.LocalizationValue("core.history.state." + previous.rawValue), locale: locale)
                            let target = L10n.string(String.LocalizationValue("core.history.state." + state.rawValue), locale: locale)
                            Text(verbatim: source + " → " + target).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        } else if event.previousTitle == nil, let title = event.title {
                            Text(verbatim: title).font(DaybookType.body).foregroundStyle(DaybookPalette.text.secondary)
                        }
                        if let previous = event.previousPriority, let priority = event.priority {
                            let source = L10n.string(String.LocalizationValue(previous.labelKey), locale: locale)
                            let target = L10n.string(String.LocalizationValue(priority.labelKey), locale: locale)
                            Text(verbatim: source + " → " + target).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        }
                        if let previous = event.previousSchedule, let schedule = event.schedule {
                            scheduleLine("core.history.schedule.before", value: previous)
                            scheduleLine("core.history.schedule.after", value: schedule)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("core.history.event")
                }
            }
        }
        .frame(maxHeight: DaybookMetrics.Window.popoverMaxHeight)
    }

    private func scheduleLine(_ key: String, value: OccurrenceSchedule) -> some View {
        let text = L10n.format(key, locale: locale, CoreTaskTimingDisplay.schedule(value, locale: locale))
        return Text(verbatim: text).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityIdentifier(key)
    }

    private func recovery(_ operation: CoreBusinessHistoryOperation, reference: CommitRequestRef) -> some View {
        Button(LocalizedStringKey("core.history." + operation.rawValue)) {
            guard history.pending?.reference == reference else { return }
            workspace.invokeBusinessHistory(operation, reference: reference)
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier("core.history." + operation.rawValue)
    }
}

extension View {
    func businessHistoryPresentation(_ workspace: CoreWorkspaceSession?) -> some View {
        overlay(alignment: .topTrailing) {
            if let workspace, let history = workspace.businessHistory, history.isPresented {
                CoreBusinessHistoryPanel(workspace: workspace, history: history)
                    .padding(.top, DaybookMetrics.controlHeight + DaybookSpacing.page)
                    .padding(.trailing, DaybookSpacing.page)
            }
        }
    }
}

extension CoreWorkspaceSession {
    func businessHistoryHeader(_ content: WorkspaceHeaderContent) -> WorkspaceHeaderContent {
        guard let businessHistory else { return content }
        let items: [(CoreBusinessHistoryOperation, String)] = [(.history, "clock.arrow.circlepath"),
            (.undo, "arrow.uturn.backward"), (.redo, "arrow.uturn.forward")]
        let actions = items.map { operation, symbol in
            WorkspaceHeaderAction(id: "core.history." + operation.rawValue, title: LocalizedStringKey("core.history." + operation.rawValue),
                systemImage: symbol, isEnabled: businessHistory.work == nil, overflowOnly: true) { [weak self] in
                    self?.invokeBusinessHistory(operation)
                }
        }
        return .init(actions: content.actions + actions, status: content.status)
    }

    func invokeBusinessHistory(_ operation: CoreBusinessHistoryOperation, reference: CommitRequestRef? = nil) {
        guard let action = registry.action(for: operation.id) as? CoreBusinessHistoryAction else { return }
        tasks.reportFeedback(action.invoke(reference: reference))
    }
}

import ApplicationCore
import Domain
import SwiftUI

struct CoreTaskStateControls: View {
    let session: CoreTaskSession
    let item: TaskRecurrencePlanItem
    var inRange = false
    var navigation: WorkspaceNavigation?
    var browseSource: CorePlanBrowseSource?

    var body: some View {
        let port = session.documentPortGeneration, page = navigation?.tabGeneration, range = session.recurrence.rangeGeneration
        let rangeTicket = browseSource == nil ? CoreTaskRangeTicket(item, in: session, navigation: navigation, inRange: inRange) : nil
        HStack(spacing: DaybookSpacing.xs) {
            ForEach(actions, id: \.rawValue) { operation in
                Button {
                    guard session.documentEditingAvailable, session.documentPortGeneration == port,
                          navigation?.tabGeneration == page, browseSource != nil || session.recurrence.rangeGeneration == range,
                          isCurrent(rangeTicket) else { return }
                    var action = input
                    if let rangeTicket {
                        guard rangeTicket.qualify(&action, in: session) else { return }
                    } else if let browseSource {
                        guard session.qualifyFilterInput(&action, reference: item.reference, location: browseSource.location) else { return }
                    }
                    session.invoke(operation, input: action)
                } label: {
                    let label = LocalizedStringKey("core." + operation.rawValue)
                    if !inRange && (operation == .complete || operation == .reopen) {
                        Image(systemName: operation == .complete ? "circle" : reopenSymbol)
                            .accessibilityLabel(Text(label))
                    } else {
                        Text(label)
                    }
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier((inRange ? "core.task.recurrence." : "core.task.state.") + operation.names[0])
            }
        }
        .disabled(session.hasPendingWrite)
    }

    private var actions: [CoreTaskOperation] {
        let baseline: (state: OccurrenceState, allowsSkipping: Bool)
        switch item {
        case .recorded(let snapshot): baseline = (snapshot.occurrence.state, snapshot.occurrence.allowsSkipping)
        case .derived(let definition, _): baseline = (.pending, definition.allowsSkipping)
        }
        return [CoreTaskOperation.complete, .reopen, .start, .cancel, .skip].filter {
            guard let command = $0.occurrenceCommand,
                  let next = try? command.resultingState(from: baseline.state, allowsSkipping: baseline.allowsSkipping) else { return false }
            return next != baseline.state
        }
    }

    private var reopenSymbol: String {
        if case .recorded(let snapshot) = item, snapshot.occurrence.state == .completed { return "checkmark.circle.fill" }
        return "arrow.uturn.backward.circle"
    }

    private var input: CoreTaskActionInput {
        switch item {
        case .recorded(let snapshot): .init(target: item.reference, snapshot: snapshot)
        case .derived(_, let selection): .init(target: selection.reference, recurrenceTarget: selection)
        }
    }

    private func isCurrent(_ range: CoreTaskRangeTicket?) -> Bool {
        if let browseSource {
            return session.acceptsPlanItem(item, source: browseSource)
        }
        return range?.matches(in: session) == true
    }
}

extension OccurrenceState {
    var labelKey: LocalizedStringKey {
        switch self {
        case .pending: "core.task.state.pending"
        case .inProgress: "core.task.state.inProgress"
        case .completed: "core.task.state.completed"
        case .skipped: "core.task.state.skipped"
        case .cancelled: "core.task.state.cancelled"
        }
    }
}

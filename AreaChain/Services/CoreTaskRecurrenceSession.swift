import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreTaskRecurrenceSession {
    typealias Range = CoreTaskPlanRange

    private var port: (any TaskRecurrencePersistencePort)?
    private let library: LibraryID
    private(set) var range: Range?
    private(set) var rangeGeneration = UUID()
    private(set) var pending: TaskRecurrenceCreation?
    private var pendingChange: (request: TaskRecurrenceChange, before: TaskRecurrenceHead)?
    private var originalInput: CoreTaskDraftOrigin?

    init(library: LibraryID, port: any TaskAggregatePersistencePort) {
        self.library = library
        self.port = port as? any TaskRecurrencePersistencePort
    }

    var isAvailable: Bool { port != nil }
    var hasPending: Bool { pending != nil || pendingChange != nil }

    func replace(_ result: any TaskAggregatePersistencePort) {
        port = result as? any TaskRecurrencePersistencePort
        clearRange()
    }

    func list(_ query: OccurrencePlanRange, filter: TaskListFilter = .init()) throws {
        guard let port else { throw CoreTaskFailure.invalidRecurrence }
        let page = try CoreTaskPlanRangeRead.read(query, library: library, port: port, filter: filter)
        rangeGeneration = UUID()
        range = page
    }

    func more() throws {
        guard let current = range, current.next != nil else { return }
        guard let port else { throw CoreTaskFailure.invalidRecurrence }
        range = try CoreTaskPlanRangeRead.read(current.query, library: library, port: port, continuing: current, filter: current.filter)
    }

    func clearRange() { range = nil; rangeGeneration = UUID() }

    func item(_ reference: OccurrenceRef) -> TaskRecurrencePlanItem? {
        range?.item(reference)
    }

    func check(_ selection: TaskRecurrenceSelection) throws {
        guard let port else { throw TaskPlanDayQueryError.staleCursor }
        do { try port.checkTaskRecurrenceSelection(selection) }
        catch TaskPersistenceError.staleRevision { throw TaskPlanDayQueryError.staleCursor }
    }

    func selection(_ ref: OccurrenceRef) -> TaskRecurrenceSelection? {
        range?.selection(ref)
    }

    func create(_ input: CoreTaskActionInput, session: CoreTaskSession) throws {
        guard let port, input.reminders == nil, !session.hasPendingWrite else { throw CoreTaskFailure.invalidRecurrence }
        let request = try CoreTaskRecurrenceInput.creation(input.fields, library: session.library)
        pending = request
        originalInput = input.origin
        try accept(port.createRecurringTask(request), session: session)
    }

    func recover(retry: Bool, session: CoreTaskSession) throws {
        if let pendingChange, let port {
            if let outcome = try port.resolveRecurringTaskChange(pendingChange.request.reference) {
                try acceptChange(outcome, session: session)
            } else if retry { try acceptChange(port.changeRecurringTask(pendingChange.request), session: session) }
            else { throw CoreTaskFailure.unresolvedRequest }
            return
        }
        guard let request = pending, let port else { throw CoreTaskFailure.invalidRecurrence }
        if let outcome = try port.resolveRecurringTaskCreation(request.reference) {
            try accept(outcome, session: session)
        } else if retry { try accept(port.createRecurringTask(request), session: session) }
        else { throw CoreTaskFailure.unresolvedRequest }
    }

    func change(_ operation: CoreTaskOperation, input: CoreTaskActionInput, session: CoreTaskSession) throws {
        guard !session.hasPendingWrite, let port, let lookup = input.recurrenceLookup else { throw CoreTaskFailure.invalidRecurrence }
        try input.beforeLifecycleAction?()
        let before = try port.readRecurringTask(lookup)
        let request = try CoreTaskRecurrenceInput.change(operation, head: before, fields: input.fields)
        try input.beforeLifecycleAction?()
        pendingChange = (request, before)
        originalInput = input.origin
        try acceptChange(port.changeRecurringTask(request), session: session)
    }

    private func accept(_ outcome: CommitOutcome<TaskRecurrenceDefinition>, session: CoreTaskSession) throws {
        guard let pending else { throw CoreTaskFailure.invalidRecurrence }
        let receipt: CommitReceipt<TaskRecurrenceDefinition>
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): receipt = value
        case .rejected:
            self.pending = nil
            originalInput = nil
            session.reportFeedback("core.tasks.conflict")
            throw CoreTaskFailure.rejected
        case .noChange, .indeterminate: throw CoreTaskFailure.unresolvedRequest
        }
        guard receipt.request == pending.reference, receipt.output == pending.input else { throw CoreTaskFailure.unresolvedRequest }
        finish("core.task.recurrence.created", session: session)
    }

    private func acceptChange(_ outcome: CommitOutcome<TaskRecurrenceHead>, session: CoreTaskSession) throws {
        guard let pendingChange else { throw CoreTaskFailure.invalidRecurrence }
        let receipt: CommitReceipt<TaskRecurrenceHead>
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): receipt = value
        case .rejected:
            self.pendingChange = nil
            originalInput = nil
            session.reportFeedback("core.tasks.conflict")
            throw CoreTaskFailure.rejected
        case .noChange, .indeterminate: throw CoreTaskFailure.unresolvedRequest
        }
        guard pendingChange.request.accepts(receipt, from: pendingChange.before) else { throw CoreTaskFailure.unresolvedRequest }
        finish("core.task.recurrence.changed", session: session)
    }

    private func finish(_ message: String, session: CoreTaskSession) {
        session.onConfirmedContentChange?()
        if case .command(_, let submitted) = originalInput, let submitted { session.commandBuffer.acknowledge(submitted) }
        if case .composer(let submitted) = originalInput { session.createDraft.acknowledge(submitted) }
        self.pending = nil
        pendingChange = nil
        originalInput = nil
        do {
            try session.refresh()
            session.reportFeedback(message)
        } catch { session.reportFeedback("core.tasks.savedRefreshFailed") }
    }

}

enum CoreTaskPlanDayRead {
    static func read(_ query: OccurrencePlanDay, library: LibraryID, port: any TaskAggregatePersistencePort,
                     after: TaskPlanDayListCursor?) throws -> TaskPlanDayPage {
        let page = try port.listTasks(plannedOn: query, limit: 100, after: after)
        guard page.items.count <= 100 else { throw TaskPlanDayQueryError.cursorMismatch }
        var previous = after.map { Self.listPosition($0.position) }
        for item in page.items {
            let reference = item.occurrence.reference, position = Self.listPosition(reference)
            guard reference.task.library == library, query.contains(item.occurrence.timing.plan),
                  previous.map({ $0 < position }) ?? true else { throw TaskPlanDayQueryError.cursorMismatch }
            previous = position
        }
        if let next = page.next {
            guard next.query == query, page.items.count == 100,
                  next.position == page.items.last?.occurrence.reference else { throw TaskPlanDayQueryError.cursorMismatch }
        }
        return page
    }

    private static func listPosition(_ reference: OccurrenceRef) -> (String, String) {
        (reference.task.object.rawValue.uuidString, reference.occurrence.rawValue.uuidString)
    }
}

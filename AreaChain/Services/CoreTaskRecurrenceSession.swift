import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreTaskRecurrenceSession {
    struct Range {
        let query: OccurrencePlanRange
        var items: [TaskRecurrencePlanItem]
        var unresolved: [TaskRecurrencePlanItem]
        var next: TaskPlanRangeCursor?
    }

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

    func list(_ query: OccurrencePlanRange) throws {
        let page = try page(query, after: nil)
        rangeGeneration = UUID()
        range = .init(query: query, items: page.items, unresolved: page.unresolved, next: page.next)
    }

    func more() throws {
        guard var current = range, let after = current.next else { return }
        let page = try page(current.query, after: after)
        let seen = Set((current.items + current.unresolved).map(\.reference))
        guard !(page.items + page.unresolved).contains(where: { seen.contains($0.reference) }), page.next != after else {
            throw TaskPlanDayQueryError.cursorMismatch
        }
        current.items += page.items
        current.unresolved += page.unresolved
        current.next = page.next
        range = current
    }

    func clearRange() { range = nil; rangeGeneration = UUID() }

    func item(_ reference: OccurrenceRef) -> TaskRecurrencePlanItem? {
        guard let range else { return nil }
        return range.items.first { $0.reference == reference } ?? range.unresolved.first { $0.reference == reference }
    }

    func check(_ selection: TaskRecurrenceSelection) throws {
        guard selection == self.selection(selection.reference), let port else { throw TaskPlanDayQueryError.staleCursor }
        do { try port.checkTaskRecurrenceSelection(selection) }
        catch TaskPersistenceError.staleRevision { throw TaskPlanDayQueryError.staleCursor }
    }

    func selection(_ ref: OccurrenceRef) -> TaskRecurrenceSelection? {
        guard let range else { return nil }
        for row in range.items + range.unresolved where row.reference == ref {
            if case .derived(_, let selection) = row { return selection }
        }
        return nil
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
        let before = try port.readRecurringTask(lookup)
        let request = try CoreTaskRecurrenceInput.change(operation, head: before, fields: input.fields)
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
        if case .command(_, let submitted) = originalInput, let submitted { session.commandBuffer.acknowledge(submitted) }
        if case .composer(let title, let body) = originalInput,
           session.createTitle.utf8.elementsEqual(title.utf8), session.createBody.utf8.elementsEqual(body.utf8) {
            session.createTitle = ""
            session.createBody = ""
        }
        self.pending = nil
        pendingChange = nil
        originalInput = nil
        do {
            try session.refresh()
            session.reportFeedback(message)
        } catch { session.reportFeedback("core.tasks.savedRefreshFailed") }
    }

    private func page(_ query: OccurrencePlanRange, after: TaskPlanRangeCursor?) throws -> TaskPlanRangePage {
        guard let port else { throw CoreTaskFailure.invalidRecurrence }
        let page = try port.listTaskPlans(in: query, limit: 100, after: after)
        let rows = page.items + page.unresolved
        guard rows.count <= 100, rows.allSatisfy(validScope), Set(rows.map(\.reference)).count == rows.count,
              page.items.allSatisfy({ query.contains($0.plan) }), page.unresolved.allSatisfy({ query.includesUnresolved($0.plan) }),
              page.next.map({ $0.query == query }) ?? true else { throw TaskPlanDayQueryError.cursorMismatch }
        return page
    }

    private func validScope(_ row: TaskRecurrencePlanItem) -> Bool {
        guard row.reference.task.library == library else { return false }
        switch row {
        case .recorded(let value): return value.definition.reference.object == row.reference.task
        case .derived(let definition, _): return definition.reference.object == row.reference.task && definition.kind == .repeating
        }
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

import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

final class TaskOccurrenceStatePersistenceTests: XCTestCase {
    func testDerivedNoChangeAndDisallowedSkipDoNotCreateRowsAndOneConnectionWinsStart() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        let task = try seedRepeat(store, allowsSkipping: false)
        let head = try store.readRecurringTask(.definition(task))
        let selection = try select(task, day: 2, in: store)
        let competing = try select(task, day: 2, in: other)
        let before = try counts(store)
        try store.checkTaskRecurrenceSelection(selection)
        for command in [OccurrenceCommand.reopen, .skip] {
            let rejected = request(command, selection: selection, fact: try fact(30))
            XCTAssertEqual(try store.commit(rejected), .rejected(.invalidInput))
            XCTAssertNil(try store.resolve(rejected.reference))
            XCTAssertEqual(try counts(store), before)
        }
        let original = request(.start, selection: selection, fact: try fact(31, unknown: true))
        let foreign = LocalTaskRequest(reference: .init(library: .fresh(), invocation: .fresh(), request: .fresh()),
            mutation: original.mutation)
        XCTAssertEqual(try store.commit(foreign), .rejected(.scopeMismatch))
        XCTAssertEqual(try counts(store), before)
        let started = try committed(store.commit(original))
        let occurrence = started.output.occurrence
        XCTAssertEqual(occurrence.reference, selection.reference)
        XCTAssertEqual(occurrence.state, .inProgress)
        XCTAssertEqual(occurrence.timing, .init(plan: selection.slot.plan))
        XCTAssertTrue(selection.matchesOrigin(of: occurrence))
        XCTAssertEqual(occurrence.facts.first?.time, try fact(31, unknown: true))
        XCTAssertEqual(try store.readRecurringTask(.definition(task)), head)
        XCTAssertEqual(try other.commit(request(.cancel, selection: competing, fact: fact(32))), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try other.commit(original), .alreadyCommitted(started))
        XCTAssertEqual(try other.resolveRecord(original.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try counts(other), [1, 1, 2, 2])
        try store.close()
        try other.close()

        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.resolve(original.reference), .alreadyCommitted(started))
        XCTAssertEqual(try reopened.readTask(selection.reference), started.output)
    }

    func testStartCancelAndSkipUndoRedoRetainTheirFactsAndOriginalTimes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let task = try seedRepeat(store, allowsSkipping: true)
        let first = try select(task, day: 2, in: store)
        let start = request(.start, selection: first, fact: try fact(31, unknown: true))
        let started = try roundTrip(start, from: .pending, to: .inProgress, in: store)
        let reminder = try DomainExamples.instant(200)
        let timed = try committed(store.commit(.init(reference: ref(), mutation: .reminders(.init(reference: first.reference,
            context: .init(expectedRevision: started.occurrence.revision, newRevision: .fresh()), reminders: [reminder, reminder]))))).output
        let cancel = request(.cancel, snapshot: timed, fact: try fact(35))
        let cancelled = try roundTrip(cancel, from: .inProgress, to: .cancelled, in: store)
        XCTAssertEqual(cancelled.occurrence.timing, timed.occurrence.timing)
        XCTAssertEqual(cancelled.definition, timed.definition)
        XCTAssertEqual(cancelled.document, timed.document)
        let reopened = try roundTrip(request(.reopen, snapshot: cancelled, fact: fact(36)), from: .cancelled, to: .pending, in: store)
        XCTAssertEqual(reopened.occurrence.timing.reminders, [reminder, reminder])

        let second = try select(task, day: 4, in: store)
        let next = try committed(store.commit(request(.start, selection: second, fact: fact(37)))).output
        let skip = request(.skip, snapshot: next, fact: try fact(38, unknown: true))
        let skipped = try roundTrip(skip, from: .inProgress, to: .skipped, in: store)
        _ = try roundTrip(request(.reopen, snapshot: skipped, fact: fact(39)), from: .skipped, to: .pending, in: store)
        XCTAssertEqual(try store.readTask(first.reference), reopened)
        XCTAssertEqual(try store.readTask(second.reference)?.occurrence.state, .pending)
        for (day, action, destination) in [(5, OccurrenceCommand.cancel, OccurrenceState.cancelled), (6, .skip, .skipped)] {
            let initial = try select(task, day: day, in: store)
            let changed = try roundTrip(request(action, selection: initial, fact: fact(Double(day) + 40)),
                from: .pending, to: destination, in: store)
            XCTAssertEqual(changed.occurrence.reference, initial.reference)
            XCTAssertEqual(changed.occurrence.timing.plan, initial.slot.plan)
        }
    }

    func testReservedOCRRequestCannotBeReusedForNewFormalStateAndOnceChildrenStayUnchanged() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let parent = try TaskAggregateExamples.snapshot(630), child = try TaskAggregateExamples.snapshot(631)
        _ = try committed(store.commit(.init(reference: ref(), mutation: .create(parent))))
        _ = try committed(store.commit(.init(reference: ref(), mutation: .create(child))))
        let root = try store.readTaskRelations(child.definition.reference.object, limit: 1, after: nil).assignment
        _ = try store.commitTaskParent(.init(reference: ref(), child: child.definition.reference.object, parent: parent.definition.reference.object,
            context: .init(expectedRevision: root.revision, newRevision: .fresh())))
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let ready = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        for command in [OccurrenceCommand.start, .cancel, .skip] {
            let denied = request(command, snapshot: parent, fact: try fact(45))
            XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(ready, edit: .bindTarget(.task(denied)))), .rejected(.invalidInput))
        }
        let legacy = request(.complete, snapshot: parent, fact: try fact(46))
        let bound = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(ready, edit: .bindTarget(.task(legacy)))))
        XCTAssertEqual(bound.bindings.map(\.request), [.task(legacy)])
        let hijack = request(.start, snapshot: parent, fact: try fact(47), reference: legacy.reference)
        XCTAssertEqual(try store.commit(hijack), .rejected(.requestIdentityMismatch))
        XCTAssertNil(try store.resolve(legacy.reference))
        _ = try roundTrip(request(.start, snapshot: parent, fact: fact(48)), from: .pending, to: .inProgress, in: store)
        XCTAssertEqual(try store.readTask(child.occurrence.reference), child)
        XCTAssertEqual(try store.readTaskRelations(child.definition.reference.object, limit: 1, after: nil).parent, parent.definition)
    }

    func testAnIdenticalSlotInADifferentTaskCannotSubstituteForACommittedSelection() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: day(2), pattern: .daily, timing: .allDay(dayCount: 1)))
        let left = try seedRepeat(store, allowsSkipping: false, using: rule)
        let right = try seedRepeat(store, allowsSkipping: false, using: rule)
        for mode in 0...2 {
            let a = try select(left, day: mode + 2, in: store), b = try select(right, day: mode + 2, in: store)
            XCTAssertNotEqual(a.reference, b.reference)
            XCTAssertEqual(a.slot, b.slot)
            XCTAssertEqual(a.basis, b.basis)
            let context = OccurrenceEditContext(expectedRevision: .fresh(), newRevision: .fresh())
            let stamp = try fact(50), reference = ref()
            func mutation(_ selection: TaskRecurrenceSelection) -> LocalTaskMutation {
                switch mode {
                case 0: .state(.init(reference: b.reference, command: .start, context: context, fact: stamp, recurrenceTarget: selection))
                case 1: .timing(.init(reference: b.reference, patch: .init(plan: .clear), context: context, recurrenceTarget: selection))
                default: .reminders(.init(reference: b.reference, context: context, reminders: [stamp.recordedAt], recurrenceTarget: selection))
                }
            }
            let original = LocalTaskRequest(reference: reference, mutation: mutation(b))
            let receipt = try committed(store.commit(original))
            let substituted = LocalTaskRequest(reference: reference, mutation: mutation(a))
            XCTAssertEqual(try store.commit(substituted), .rejected(.requestIdentityMismatch))
            XCTAssertNil(try store.readTask(a.reference))
            XCTAssertEqual(try store.commit(original), .alreadyCommitted(receipt))
        }
    }

    private func roundTrip(_ original: LocalTaskRequest, from: OccurrenceState, to: OccurrenceState, in store: TemporaryTaskStore) throws
        -> TaskAggregateSnapshot {
        let receipt = try committed(store.commit(original)), saved = receipt.output
        guard case .state(let edit) = original.mutation else { throw TaskPersistenceError.corruptRecord }
        let business = try XCTUnwrap(saved.occurrence.facts.last)
        XCTAssertEqual(business.command, edit.command)
        XCTAssertEqual(business.time, edit.fact)
        let undoTime = try DomainExamples.instant(700), redoTime = try DomainExamples.instant(800)
        let undone = try apply(.undo, time: undoTime, in: store)
        let redone = try apply(.redo, time: redoTime, in: store)
        XCTAssertEqual(undone.occurrence.effectiveState.state, from)
        XCTAssertEqual(redone.occurrence.effectiveState.state, to)
        XCTAssertEqual(redone.occurrence.reference, edit.reference)
        XCTAssertEqual(Array(redone.occurrence.facts.dropLast(2)), saved.occurrence.facts)
        XCTAssertEqual(redone.occurrence.facts.suffix(2).map(\.time.recordedAt), [undoTime, redoTime])
        XCTAssertEqual(redone.occurrence.facts.suffix(2).compactMap { $0.restoration?.original }, [original.reference, original.reference])
        XCTAssertNotEqual(business.time.recordedAt, redoTime)
        XCTAssertEqual(try store.resolve(original.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.readTask(edit.reference), redone)
        return redone
    }

    private func apply(_ direction: BusinessHistoryDirection, time: Instant, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        guard case .ready(let candidate) = try store.readBusinessHistory().availability(direction) else {
            throw TaskPersistenceError.corruptRecord
        }
        let output = try committed(store.commitBusinessHistory(.init(reference: ref(), direction: direction, candidate: candidate,
            newRevision: .fresh(), time: time))).output
        guard case .occurrence(let value) = output.output else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private func request(_ command: OccurrenceCommand, selection: TaskRecurrenceSelection, fact: OccurrenceFactInput) -> LocalTaskRequest {
        .init(reference: ref(), mutation: .state(.init(reference: selection.reference, command: command,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), fact: fact, recurrenceTarget: selection)))
    }

    private func request(_ command: OccurrenceCommand, snapshot: TaskAggregateSnapshot, fact: OccurrenceFactInput,
                         reference: CommitRequestRef? = nil) -> LocalTaskRequest {
        let item = snapshot.occurrence
        return .init(reference: reference ?? ref(), mutation: .state(.init(reference: item.reference, command: command,
            context: .init(expectedRevision: item.revision, newRevision: .fresh()), fact: fact)))
    }

    private func seedRepeat(_ store: TemporaryTaskStore, allowsSkipping: Bool, using suppliedRule: TaskRecurrenceRule? = nil) throws -> ObjectRef {
        let task = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: task, revision: .fresh()), title: "Formal repeat",
            kind: .repeating, allowsSkipping: allowsSkipping)
        let body = try ContentDocument(owner: .init(object: task, kind: .taskDescription), revision: .fresh(),
            blocks: [.init(id: .fresh(), content: .paragraph("Shared body"))])
        let rule = try suppliedRule ?? TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: day(2), pattern: .daily, timing: .allDay(dayCount: 1)))
        _ = try committed(store.createRecurringTask(.init(reference: ref(), input: .init(definition: definition, document: body, rule: rule))))
        return task
    }

    private func select(_ task: ObjectRef, day date: Int, in store: TemporaryTaskStore) throws -> TaskRecurrenceSelection {
        let range = try OccurrencePlanRange(dates: .singleDay(day(date)), zone: .init("UTC"))
        let row = try XCTUnwrap(store.listTaskPlans(in: range, limit: 20).items.first { $0.reference.task == task })
        guard case .derived(_, let selection) = row else { throw TaskPersistenceError.corruptRecord }
        return selection
    }

    private func counts(_ store: TemporaryTaskStore) throws -> [Int] {
        try store.queue.read { db in
            try ["tasks", "occurrences", "requests", "business_effects"].map { try XCTUnwrap(Int.fetchOne(db, sql: "SELECT count(*) FROM " + $0)) }
        }
    }
    private func committed<T>(_ value: CommitOutcome<T>) throws -> CommitReceipt<T> {
        guard case .committed(let receipt) = value else { throw TaskPersistenceError.unavailable }
        return receipt
    }
    private func fact(_ value: Double, unknown: Bool = false) throws -> OccurrenceFactInput {
        try .init(occurredAt: unknown ? .unknown : .known(DomainExamples.instant(value)),
            recordedAt: DomainExamples.instant(value + 10), source: .user)
    }
    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func day(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 3, day: day) }
}

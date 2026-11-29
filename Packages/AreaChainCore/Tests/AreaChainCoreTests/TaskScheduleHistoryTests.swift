import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskScheduleHistoryTests: XCTestCase {
    func testOriginalPlanAndDeadlineKindsRestoreExactlyAndLeaveSiblingExecutionUntouched() throws {
        let zone = try PlanningTimeZone("America/New_York")
        let day = try CivilDate(year: 2026, month: 11, day: 2)
        let point = try ZonedInstant(instant: DomainExamples.instant(200), timeZone: zone)
        let interval = try PlannedInterval(start: DomainExamples.instant(300), endExclusive: DomainExamples.instant(400), timeZone: zone)
        let alternate = try PlannedInterval(start: DomainExamples.instant(500), endExclusive: DomainExamples.instant(600), timeZone: zone)
        let timedDeadline = try OccurrenceDeadline.instant(DomainExamples.instant(450))
        let cases: [(OccurrenceSchedule, OccurrenceTimingPatch)] = [
            (.init(plan: .unscheduled, deadline: nil), .init(plan: .set(interval))),
            (.init(plan: .allDay(try .singleDay(day)), deadline: .date(day, timeZone: zone)), .init(plan: .clear)),
            (.init(plan: .point(point), deadline: .date(day, timeZone: zone)), .init(deadline: .set(timedDeadline))),
            (.init(plan: .interval(interval), deadline: timedDeadline), .init(plan: .set(alternate), deadline: .clear))
        ]
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        for (index, (schedule, patch)) in cases.enumerated() {
            let original = try seed(index, schedule: schedule, on: store)
            let sibling = try addSibling(original, on: store)
            let changed = try output(store.commit(request(original, patch)))
            XCTAssertEqual(changed.occurrence.timing, patch.applying(to: original.occurrence.timing))
            let undone = try changeSchedule(.undo, from: changed, to: original.occurrence.timing.schedule, on: store)
            XCTAssertEqual(undone.occurrence.timing, original.occurrence.timing)
            let redone = try changeSchedule(.redo, from: undone, to: changed.occurrence.timing.schedule, on: store)
            XCTAssertEqual(redone.occurrence.timing, changed.occurrence.timing)
            XCTAssertEqual(try store.readOccurrence(sibling.reference), sibling)
        }
    }

    func testScheduleHistoryCrossesStateRemindersPriorityAndDescriptionInBothOrders() throws {
        for scheduleFirst in [true, false] {
            let fixture = try TaskStoreExamples(), store = try fixture.open()
            let initial = try seed(90, schedule: .init(plan: .unscheduled, deadline: nil), on: store)
            let deadline = try OccurrenceDeadline.instant(DomainExamples.instant(350))
            let patch = OccurrenceTimingPatch(deadline: .set(deadline))
            let first = try scheduleFirst ? output(store.commit(request(initial, patch))) : addingOtherEffects(initial, on: store)
            let final = try scheduleFirst ? addingOtherEffects(first, on: store) : output(store.commit(request(first, patch)))
            var current = final
            for _ in 0..<5 { current = try verifyInterleaved(.undo, current: current, on: store) }
            XCTAssertEqual(current.occurrence.timing, initial.occurrence.timing)
            XCTAssertEqual(current.occurrence.state, .pending)
            XCTAssertEqual(current.definition.title, initial.definition.title)
            for _ in 0..<5 { current = try verifyInterleaved(.redo, current: current, on: store) }
            XCTAssertEqual(current.occurrence.timing, final.occurrence.timing)
            XCTAssertEqual(current.occurrence.state, .completed)
            XCTAssertEqual(current.occurrence.facts.first, final.occurrence.facts.first)
            XCTAssertEqual(current.occurrence.facts.count, 3)
            XCTAssertEqual(current.definition.priority, final.definition.priority)
            XCTAssertEqual(current.document.blocks, final.document.blocks)
            try store.close()
            let reopened = try fixture.open()
            XCTAssertEqual(try reopened.readTask(current.occurrence.reference), current)
            try reopened.close()
        }
    }

    func testStaleAndReplayIdentityNoChangeAndColdOriginalReceipts() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), other = try fixture.open()
        defer { try? other.close() }
        let initial = try seed(90, schedule: .init(plan: .unscheduled, deadline: nil), on: first)
        let deadline = try OccurrenceDeadline.instant(DomainExamples.instant(72))
        let patch = OccurrenceTimingPatch(deadline: .set(deadline))
        let ordinary = request(initial, patch)
        let saved = try output(first.commit(ordinary))
        XCTAssertEqual(try other.commit(request(initial, .init())), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try other.commit(request(initial, .init(), reference: ordinary.reference)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try other.resolveTag(ordinary.reference), .rejected(.requestIdentityMismatch))
        guard case .noChange(let same) = try other.commit(request(saved, patch)) else { return XCTFail("同截止应无变化") }
        XCTAssertEqual(same.output, saved)
        XCTAssertEqual(try other.readBusinessHistory().events.map(\.kind), [.taskSchedule, .task])
        let staleUndo = try history(.undo, on: first)
        let fresh = request(saved, .init(deadline: .clear))
        let updated = try output(other.commit(fresh))
        XCTAssertEqual(try first.commitBusinessHistory(staleUndo), .rejected(.expectedStateMismatch))
        let undo = try history(.undo, on: first)
        guard case .committed(let receipt) = try first.commitBusinessHistory(undo) else { return XCTFail("未保存改期补偿") }
        XCTAssertEqual(receipt.output.event.previousSchedule, updated.occurrence.timing.schedule)
        XCTAssertEqual(receipt.output.event.schedule, saved.occurrence.timing.schedule)
        try first.close()

        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.resolveBusinessHistory(undo.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try reopened.commitBusinessHistory(undo), .alreadyCommitted(receipt))
        XCTAssertEqual(try output(reopened.commit(ordinary)), saved)
        let different = BusinessHistoryCommand(reference: undo.reference, direction: undo.direction, candidate: undo.candidate,
                                               newRevision: .fresh(), time: undo.time)
        XCTAssertEqual(try reopened.commitBusinessHistory(different), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try reopened.resolve(undo.reference), .rejected(.requestIdentityMismatch))
    }

    func testOrdinaryAndOCRCannotPublishScheduleCompensation() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let initial = try seed(90, schedule: .init(plan: .unscheduled, deadline: nil), on: store)
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let page = try OCRExamples.result(job.definition, ordinal: 0)
        let completed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .recordPage(ordinal: 0, result: page))))
        let deadline = try OccurrenceDeadline.instant(DomainExamples.instant(100))
        let ordinary = request(initial, .init(deadline: .set(deadline)))
        let actual = try output(store.commit(ordinary))
        let forged = TaskAggregateExamples.request(.scheduleHistory(.init(reference: initial.occurrence.reference,
            context: .init(expectedRevision: actual.occurrence.revision, newRevision: .fresh()), schedule: initial.occurrence.timing.schedule)))
        XCTAssertEqual(try store.commit(forged), .rejected(.invalidInput))
        XCTAssertNil(try store.resolve(forged.reference))
        for intent in [ordinary, forged] {
            let binding = OCRStoreExamples.change(completed, edit: .bindTarget(.task(intent)))
            XCTAssertEqual(try store.commitOCR(binding), .rejected(.invalidInput))
            XCTAssertNil(try store.resolveOCR(binding.reference))
        }
        XCTAssertEqual(try store.readTask(initial.occurrence.reference), actual)
    }

    private func seed(_ index: Int, schedule: OccurrenceSchedule, on store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let item = try TaskAggregateExamples.snapshot(810 + index)
        let repeated = try DomainExamples.instant(85), earlier = try DomainExamples.instant(15)
        let occurrence = try TaskOccurrence(definition: item.definition, id: item.occurrence.reference.occurrence, revision: item.occurrence.revision,
            timing: .init(plan: schedule.plan, deadline: schedule.deadline, reminders: [repeated, earlier, repeated]))
        let aggregate = try TaskAggregateSnapshot(definition: item.definition, occurrence: occurrence, document: item.document)
        return try output(store.commit(TaskAggregateExamples.request(.create(aggregate))))
    }

    private func addSibling(_ item: TaskAggregateSnapshot, on store: TemporaryTaskStore) throws -> TaskOccurrence {
        let sibling = try TaskOccurrence(definition: item.definition, id: .fresh(), revision: .fresh(), timing: item.occurrence.timing)
        try store.queue.write { db in
            let ref = sibling.reference
            try db.execute(sql: "INSERT INTO occurrences(library,task,occurrence,revision,payload) VALUES (?,?,?,?,?)",
                arguments: [ref.task.library.rawValue.uuidString, ref.task.object.rawValue.uuidString, ref.occurrence.rawValue.uuidString,
                    sibling.revision.rawValue.uuidString, TaskSnapshotCoding.encode(sibling)])
            try OccurrenceRevisionHistory.reserve(sibling, in: db)
        }
        return sibling
    }

    private func addingOtherEffects(_ item: TaskAggregateSnapshot, on store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let complete = try output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(item, command: .complete))))
        let reminders = try TaskRemindersEdit(reference: complete.occurrence.reference,
            context: .init(expectedRevision: complete.occurrence.revision, newRevision: .fresh()), reminders: [DomainExamples.instant(99)])
        let reminded = try output(store.commit(TaskAggregateExamples.request(.reminders(reminders))))
        let priority = TaskPriorityEdit(reference: reminded.occurrence.reference, expectedDefinition: reminded.definition.reference.revision,
                                        newDefinition: .fresh(), priority: .important)
        let prioritized = try output(store.commit(TaskAggregateExamples.request(.priority(priority))))
        return try output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(prioritized, title: "Edited", body: "New"))))
    }

    private func verifyInterleaved(
        _ direction: BusinessHistoryDirection, current: TaskAggregateSnapshot, on store: TemporaryTaskStore
    ) throws -> TaskAggregateSnapshot {
        let command = try history(direction, on: store)
        guard case .committed(let saved) = try store.commitBusinessHistory(command) else { throw TaskPersistenceError.staleRevision }
        if case .taskSchedule(let change) = saved.output.output { try assertPreservation(current, change, on: store) }
        return try XCTUnwrap(store.readTask(current.occurrence.reference))
    }

    private func changeSchedule(
        _ direction: BusinessHistoryDirection, from current: TaskAggregateSnapshot, to schedule: OccurrenceSchedule, on store: TemporaryTaskStore
    ) throws -> TaskAggregateSnapshot {
        let command = try history(direction, on: store)
        guard case .committed(let saved) = try store.commitBusinessHistory(command), case .taskSchedule(let result) = saved.output.output else {
            throw TaskPersistenceError.staleRevision
        }
        XCTAssertEqual(saved.output.event.previousSchedule, current.occurrence.timing.schedule)
        XCTAssertEqual(saved.output.event.schedule, schedule)
        XCTAssertEqual(result.occurrence.timing.schedule, schedule)
        try assertPreservation(current, result, on: store)
        return result
    }

    private func assertPreservation(_ before: TaskAggregateSnapshot, _ after: TaskAggregateSnapshot, on store: TemporaryTaskStore) throws {
        XCTAssertEqual(after.occurrence.timing.reminders, before.occurrence.timing.reminders)
        XCTAssertEqual(after.occurrence.facts, before.occurrence.facts)
        XCTAssertEqual(after.occurrence.state, before.occurrence.state)
        XCTAssertEqual(after.definition, before.definition)
        XCTAssertEqual(after.document, before.document)
        XCTAssertNotEqual(after.occurrence.revision, before.occurrence.revision)
        XCTAssertEqual(try store.readOccurrence(after.occurrence.reference), after.occurrence)
    }

    private func request(
        _ item: TaskAggregateSnapshot, _ patch: OccurrenceTimingPatch, reference: CommitRequestRef? = nil
    ) -> LocalTaskRequest {
        TaskAggregateExamples.request(.timing(.init(reference: item.occurrence.reference, patch: patch,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()))), reference: reference)
    }

    private func history(_ direction: BusinessHistoryDirection, on store: TemporaryTaskStore) throws -> BusinessHistoryCommand {
        guard case .ready(let candidate) = try store.readBusinessHistory().availability(direction) else { throw TaskPersistenceError.staleRevision }
        return try .init(reference: .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()), direction: direction,
            candidate: candidate, newRevision: .fresh(), newContentRevision: candidate.current.document.map { _ in .fresh() },
            time: DomainExamples.instant(800))
    }

    private func output(_ outcome: CommitOutcome<TaskAggregateSnapshot>) throws -> TaskAggregateSnapshot {
        try TaskAggregateExamples.output(outcome)
    }
}

import ApplicationCore
import CoreContracts
import Domain
import LocalData
import TaskStoreCoding
import XCTest

final class TaskReminderPersistenceTests: XCTestCase {
    func testReminderOrderDuplicatesConflictAndOriginalReplayAcrossReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let original = try seed(store)
        let repeated = try DomainExamples.instant(100), later = try DomainExamples.instant(200)
        let reminders = [later, repeated, later]
        let change = request(original, reminders)
        let other = try fixture.open()
        defer { try? other.close() }
        let edited = try TaskAggregateExamples.output(store.commit(change))
        XCTAssertEqual(edited.occurrence.timing.reminders, reminders)
        XCTAssertEqual(edited.occurrence.timing.plan, original.occurrence.timing.plan)
        XCTAssertEqual(edited.occurrence.timing.deadline, original.occurrence.timing.deadline)
        XCTAssertEqual(edited.definition, original.definition)
        XCTAssertEqual(edited.document, original.document)
        let stale = request(original, [])
        XCTAssertEqual(try other.commit(stale), .rejected(.expectedStateMismatch))
        XCTAssertNil(try other.resolve(stale.reference))
        let same = request(edited, reminders)
        guard case .noChange(let receipt) = try other.commit(same) else { return XCTFail("重复提交同值应无变化") }
        XCTAssertEqual(receipt.output.occurrence.revision, edited.occurrence.revision)
        let wrong = request(original, [repeated, later], reference: change.reference)
        XCTAssertEqual(try other.commit(wrong), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try other.resolveTag(change.reference), .rejected(.requestIdentityMismatch))
        let history = try other.readBusinessHistory()
        XCTAssertEqual(history.events.filter { $0.kind == .taskReminders }.count, 1)
        XCTAssertEqual(history.events.first?.previousReminders, original.occurrence.timing.reminders)
        XCTAssertEqual(history.events.first?.reminders, reminders)
        try store.close()

        let reopened = try fixture.open()
        defer { try? reopened.close() }
        guard case .alreadyCommitted(let saved)? = try reopened.resolve(change.reference) else { return XCTFail("应读取原持久回执") }
        XCTAssertEqual(saved.output, edited)
        XCTAssertEqual(try reopened.readOccurrence(original.occurrence.reference), edited.occurrence)
        let cleared = try TaskAggregateExamples.output(reopened.commit(request(edited, [])))
        XCTAssertEqual(cleared.occurrence.timing.reminders, [])
        XCTAssertEqual(try TaskAggregateExamples.output(reopened.commit(change)), edited)
        XCTAssertEqual(try reopened.readTask(original.occurrence.reference), cleared)
        XCTAssertEqual(try TaskAggregateCoding.request(from: TaskAggregateCoding.encode(change)), change)
    }

    func testReminderAndStateHistoryCanUndoRedoAcrossPriorityAndDescription() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let original = try seed(store)
        let reminder = try DomainExamples.instant(42)
        let completed = try TaskAggregateExamples.output(store.commit(
            TaskAggregateExamples.request(TaskAggregateExamples.state(original, command: .complete))))
        let reminded = try TaskAggregateExamples.output(store.commit(request(completed, [reminder, reminder])))
        let priority = TaskPriorityEdit(reference: reminded.occurrence.reference, expectedDefinition: reminded.definition.reference.revision,
                                        newDefinition: .fresh(), priority: .important)
        let prioritized = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.priority(priority))))
        let edited = try TaskAggregateExamples.output(store.commit(
            TaskAggregateExamples.request(TaskAggregateExamples.edit(prioritized, title: "Edited", body: "Changed"))))
        XCTAssertEqual(edited.occurrence, reminded.occurrence)
        _ = try history(.undo, store)
        _ = try history(.undo, store)
        let undone = try remindersOutput(history(.undo, store))
        XCTAssertEqual(undone.occurrence.timing, completed.occurrence.timing)
        XCTAssertEqual(undone.occurrence.facts, completed.occurrence.facts)
        XCTAssertEqual(try store.readOccurrence(undone.occurrence.reference), undone.occurrence)
        _ = try history(.undo, store)
        _ = try history(.redo, store)
        let redo = try remindersOutput(history(.redo, store))
        XCTAssertEqual(redo.occurrence.timing.reminders, [reminder, reminder])
        XCTAssertEqual(redo.occurrence.timing.plan, original.occurrence.timing.plan)
        XCTAssertEqual(redo.occurrence.timing.deadline, original.occurrence.timing.deadline)
        XCTAssertEqual(redo.occurrence.facts.first, completed.occurrence.facts.first)
        XCTAssertEqual(redo.occurrence.facts.count, 3)
        XCTAssertEqual(try store.readTask(redo.occurrence.reference), redo)
        _ = try history(.redo, store)
        _ = try history(.redo, store)
        let final = try XCTUnwrap(store.readTask(redo.occurrence.reference))
        XCTAssertEqual(final.definition.priority, .important)
        XCTAssertEqual(final.document.blocks, edited.document.blocks)
        XCTAssertEqual(final.occurrence, redo.occurrence)
    }

    func testFormalScheduleCanBeUndoneButPrimitiveStillBlocksAndOCRRejectsReminderEdits() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let original = try seed(store)
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let page = try OCRExamples.result(job.definition, ordinal: 0)
        let completed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .recordPage(ordinal: 0, result: page))))
        let primitive = try store.applyOccurrence(original.occurrence.reference, command: .complete,
            context: .init(expectedRevision: original.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(500))
        let timed = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.timing(.init(reference: original.occurrence.reference,
            patch: .init(deadline: .set(.instant(try DomainExamples.instant(25)))),
            context: .init(expectedRevision: primitive.occurrence.revision, newRevision: .fresh()))))))
        XCTAssertEqual(timed.occurrence.timing.reminders, original.occurrence.timing.reminders)
        let reminder = request(timed, [])
        let cleared = try TaskAggregateExamples.output(store.commit(reminder))
        guard case .reminders(let edit) = request(cleared, timed.occurrence.timing.reminders).mutation else { return XCTFail("应准备提醒请求") }
        let fabricated = TaskAggregateExamples.request(.remindersHistory(edit))
        XCTAssertEqual(try store.commit(fabricated), .rejected(.invalidInput))
        XCTAssertNil(try store.resolve(fabricated.reference))
        for target in [reminder, fabricated] {
            let change = OCRStoreExamples.change(completed, edit: .bindTarget(.task(target)))
            XCTAssertEqual(try store.commitOCR(change), .rejected(.invalidInput))
            XCTAssertNil(try store.resolveOCR(change.reference))
        }
        let undone = try remindersOutput(history(.undo, store))
        XCTAssertEqual(undone.occurrence.timing, timed.occurrence.timing)
        let schedule = try history(.undo, store)
        guard case .taskSchedule(let restored) = schedule.output else { return XCTFail("原正式改期应能补偿") }
        XCTAssertEqual(restored.occurrence.timing, original.occurrence.timing)
        XCTAssertEqual(restored.occurrence.facts, primitive.occurrence.facts)
        guard case .blocked(let barrier) = try store.readBusinessHistory().undo else { return XCTFail("缺原请求前像的写入仍须阻止跨越") }
        XCTAssertEqual(barrier.kind, .primitiveOccurrence)
    }

    private func seed(_ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let template = try TaskAggregateExamples.snapshot(800, title: "Reminder history")
        let point = try ZonedInstant(instant: DomainExamples.instant(300), timeZone: PlanningTimeZone("Asia/Shanghai"))
        let timing = try OccurrenceTiming(plan: .point(point), deadline: .instant(DomainExamples.instant(400)),
                                          reminders: [DomainExamples.instant(20)])
        let occurrence = try TaskOccurrence(definition: template.definition, id: template.occurrence.reference.occurrence,
                                            revision: template.occurrence.revision, timing: timing)
        let initial = try TaskAggregateSnapshot(definition: template.definition, occurrence: occurrence, document: template.document)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(initial))))
    }

    private func request(_ current: TaskAggregateSnapshot, _ reminders: [Instant], reference: CommitRequestRef? = nil) -> LocalTaskRequest {
        TaskAggregateExamples.request(.reminders(.init(reference: current.occurrence.reference,
            context: .init(expectedRevision: current.occurrence.revision, newRevision: .fresh()), reminders: reminders)), reference: reference)
    }

    private func history(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore) throws -> BusinessHistoryApplied {
        guard case .ready(let candidate) = try store.readBusinessHistory().availability(direction) else {
            XCTFail("应可执行该历史方向")
            throw TaskPersistenceError.unavailable
        }
        let command = BusinessHistoryCommand(reference: .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()),
            direction: direction, candidate: candidate, newRevision: .fresh(), newContentRevision: candidate.current.document.map { _ in .fresh() },
            time: try DomainExamples.instant(505))
        guard case .committed(let saved) = try store.commitBusinessHistory(command) else {
            XCTFail("应获得补偿回执")
            throw TaskPersistenceError.unavailable
        }
        XCTAssertEqual(try store.resolveBusinessHistory(command.reference), .alreadyCommitted(saved))
        return saved.output
    }

    private func remindersOutput(_ applied: BusinessHistoryApplied) throws -> TaskAggregateSnapshot {
        guard case .taskReminders(let output) = applied.output else {
            XCTFail("应确认当前执行提醒")
            throw TaskPersistenceError.unavailable
        }
        return output
    }
}

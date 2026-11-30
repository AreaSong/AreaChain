import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskLifecyclePersistenceTests: XCTestCase {
    func testRecycleOnlyChangesDefinitionAndRestoresPriorBodyAndParentIdentity() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        let parent = try seed(first, index: 0, title: "Lifecycle Parent Needle")
        let child = try seed(first, index: 1, title: "Unchanged child")
        let object = parent.definition.reference.object, childID = child.definition.reference.object
        let relations = try first.readTaskRelations(childID, limit: 10, after: nil)
        let assignment = TaskParentRequest(reference: ref(), child: childID, parent: object,
            context: .init(expectedRevision: relations.assignment.revision, newRevision: .fresh()))
        _ = try receipt(first.commitTaskParent(assignment))
        let staleExecution = try TaskAggregateExamples.request(TaskAggregateExamples.state(parent, command: .complete))
        let search = try ContentSearchExamples.search(first, "Lifecycle Parent Needle")
        let recycle = try request(parent.definition.reference, recycled: true, at: "2026-03-03T00:00:00Z")
        let archived = try receipt(second.commitTaskLifecycle(recycle))
        XCTAssertTrue(archived.output.definition.isRecycled)
        XCTAssertEqual(archived.output.document, parent.document)
        XCTAssertNil(try first.readDefinition(object))
        XCTAssertNil(try first.readOccurrence(parent.occurrence.reference))
        XCTAssertEqual(try first.queue.read { try first.occurrence(parent.occurrence.reference, in: $0) }, parent.occurrence)
        XCTAssertNil(try first.readTask(parent.occurrence.reference))
        XCTAssertNil(try first.readObjectDocument(object))
        XCTAssertNil(try first.readDocument(parent.document.owner))
        XCTAssertThrowsError(try first.readLocation(.fixed(parent.document.version), position: .object))
        XCTAssertThrowsError(try first.openSearchHit(search, object: object, location: .title))
        XCTAssertEqual(try ContentSearchExamples.search(first, "Lifecycle Parent Needle").knownCount, 0)
        XCTAssertEqual(try first.listTaskDefinitions(limit: 1, after: nil).items.map(\.definition), [child.definition])
        XCTAssertEqual(try first.listTasks(limit: 1, after: nil).items, [child])
        let hidden = try first.readTaskRelations(childID, limit: 10, after: nil)
        XCTAssertEqual(hidden.assignment.parent, object)
        XCTAssertTrue(hidden.hasRecycledParent)
        XCTAssertNil(hidden.parent)
        XCTAssertThrowsError(try first.readTaskRelations(object, limit: 10, after: nil))
        XCTAssertEqual(try first.commit(staleExecution), .rejected(.expectedStateMismatch))
        try first.close()
        try second.close()

        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.resolveTaskLifecycle(recycle.reference), .alreadyCommitted(archived))
        XCTAssertEqual(try reopened.inspectRecycledTaskDefinition(archived.output.definition.reference), archived.output)
        let restore = try request(archived.output.definition.reference, recycled: false, at: "2026-03-05T00:00:00Z")
        let current = try receipt(reopened.commitTaskLifecycle(restore)).output
        XCTAssertEqual(current.document, parent.document)
        XCTAssertEqual(try reopened.readTaskRelations(childID, limit: 10, after: nil).parent, current.definition)
        XCTAssertEqual(try reopened.readLocation(.fixed(parent.document.version), position: .object).object.document, parent.document)
        XCTAssertEqual(try reopened.readOccurrence(parent.occurrence.reference), parent.occurrence)
        XCTAssertEqual(try reopened.commit(staleExecution), .rejected(.expectedStateMismatch))
        XCTAssertNil(try reopened.resolve(staleExecution.reference))
        XCTAssertEqual(try reopened.commitTaskLifecycle(recycle), .alreadyCommitted(archived))
        XCTAssertEqual(try reopened.readTaskDefinitionContent(.definition(object)), current)
        guard case .blocked(let event) = try reopened.readBusinessHistory().undo else { return XCTFail("Expected lifecycle barrier") }
        XCTAssertEqual(event.kind, .taskRestore)
        let fresh = LocalTaskRequest(reference: ref(), mutation: staleExecution.mutation,
            lifecycleRevision: current.definition.lifecycle?.revision)
        XCTAssertEqual(try TaskAggregateExamples.output(reopened.commit(fresh)).occurrence.state, .completed)
    }

    func testRecoveringEarlierChildInvalidatesActiveChildPaginationWithoutChangingParentRevision() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let parent = try seed(first, index: 8, title: "Parent")
        let children = try (0...2).map { try seed(first, index: $0, title: "Child \($0)") }
        let owner = parent.definition.reference.object
        for child in children {
            let object = child.definition.reference.object
            let current = try first.readTaskRelations(object, limit: 1, after: nil)
            let assignment = TaskParentRequest(reference: ref(), child: object, parent: owner,
                context: .init(expectedRevision: current.assignment.revision, newRevision: .fresh()))
            _ = try receipt(first.commitTaskParent(assignment))
        }
        let archived = try receipt(second.commitTaskLifecycle(request(children[0].definition.reference, recycled: true,
            at: "2026-03-03T00:00:00Z"))).output
        let narrowPage = try first.readTaskRelations(owner, limit: 1, after: nil)
        XCTAssertEqual(narrowPage.children, [children[1].definition])
        let cursor = try XCTUnwrap(narrowPage.next)
        let restored = try receipt(second.commitTaskLifecycle(request(archived.definition.reference, recycled: false,
            at: "2026-03-04T00:00:00Z"))).output
        XCTAssertThrowsError(try first.readTaskRelations(owner, limit: 1, after: cursor)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        let freshPage = try first.readTaskRelations(owner, limit: 1, after: nil)
        XCTAssertEqual(freshPage.children, [restored.definition])
        XCTAssertEqual(freshPage.assignment.revision, narrowPage.assignment.revision)
        _ = try receipt(second.commitTaskLifecycle(request(parent.definition.reference, recycled: true,
            at: "2026-03-05T00:00:00Z")))
        let child = children[2].definition.reference.object
        let old = try first.readTaskRelations(child, limit: 1, after: nil)
        XCTAssertEqual(old.assignment.parent, owner)
        XCTAssertTrue(old.hasRecycledParent)
        let detached = try receipt(first.commitTaskParent(.init(reference: ref(), child: child, parent: nil,
            context: .init(expectedRevision: old.assignment.revision, newRevision: .fresh())))).output
        XCTAssertNil(detached.parent)
        XCTAssertEqual(try first.readTask(children[2].occurrence.reference), children[2])
    }

    func testTitleChangeIsNotALifecycleFenceAndReverseTimeOrRequestReuseCannotWrite() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let item = try seed(store, index: 0, title: "Test Task")
        let recycled = try request(item.definition.reference, recycled: true, at: "2026-03-03T00:00:00Z")
        let archived = try receipt(store.commitTaskLifecycle(recycled)).output
        let reversed = try request(archived.definition.reference, recycled: false, at: "2026-03-02T23:59:59Z")
        XCTAssertEqual(try store.commitTaskLifecycle(reversed), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveTaskLifecycle(reversed.reference))
        let restore = try request(archived.definition.reference, recycled: false, at: "2026-03-03T00:00:00Z")
        let active = try receipt(store.commitTaskLifecycle(restore)).output
        let oldScope = LocalTaskRequest(reference: ref(), mutation: try TaskAggregateExamples.state(item, command: .complete),
            lifecycleRevision: active.definition.lifecycle?.revision)
        let edit = TaskDefinitionEdit(expected: active.definition.reference, newRevision: .fresh(), title: "Renamed",
            documentContext: .init(owner: active.document.owner, expectedRevision: active.document.revision, newRevision: .fresh()))
        let changed = try receipt(store.commitTaskDefinition(.init(reference: ref(), edit: edit))).output
        XCTAssertEqual(changed.definition.lifecycle, active.definition.lifecycle)
        XCTAssertEqual(try store.commitTaskLifecycle(.init(reference: restore.reference, expected: archived.definition.reference,
            revision: restore.revision, recycled: false, effectiveAt: try instant("2026-03-03T00:00:01Z"))), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolve(restore.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try TaskAggregateExamples.output(store.commit(oldScope)).definition, changed.definition)
    }

    func testRecurringLifecycleUsesOriginalSlotsAndKeepsProtectedExecution() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let creation = try recurring()
        let object = creation.input.definition.reference.object
        _ = try receipt(store.createRecurringTask(creation))
        let before = try store.readTaskDefinitionContent(.definition(object))
        let rules = try store.readRecurringTask(.definition(object))
        let firstPage = try store.listTaskPlans(in: range(2, 7), limit: 20)
        let oldTicket = try selection(firstPage.items[0])
        let protected = try selection(firstPage.items[2])
        let completed = try receipt(store.commit(try complete(protected))).output
        let archived = try receipt(store.commitTaskLifecycle(request(before.definition.reference, recycled: true,
            at: "2026-03-03T09:00:00Z"))).output
        XCTAssertTrue(try store.listTaskPlans(in: range(2, 7), limit: 20).items.isEmpty)
        XCTAssertThrowsError(try store.readRecurringTask(.definition(object)))
        let restored = try receipt(store.commitTaskLifecycle(request(archived.definition.reference, recycled: false,
            at: "2026-03-05T09:00:00Z"))).output
        let restoredRules = try store.readRecurringTask(.definition(object))
        XCTAssertEqual(restoredRules.rule, rules.rule)
        XCTAssertEqual(restoredRules.commit, rules.commit)
        XCTAssertEqual(restoredRules.lifecycleRevision, restored.definition.lifecycle?.revision)
        let after = try store.listTaskPlans(in: range(2, 7), limit: 20).items
        // 3 日在闭端点被抑制，4 日受保护事实仍在，5 日在开端点恢复生成。
        XCTAssertEqual(Set(after.map(\.reference)), Set([0, 2, 3, 4, 5].map { firstPage.items[$0].reference }))
        XCTAssertEqual(try store.readOccurrence(protected.reference), completed.occurrence)
        XCTAssertEqual(try store.commit(try complete(oldTicket)), .rejected(.expectedStateMismatch))
        XCTAssertThrowsError(try store.checkTaskRecurrenceSelection(oldTicket))
        let currentTicket = try selection(XCTUnwrap(after.first(where: { $0.reference == oldTicket.reference })))
        XCTAssertEqual(try receipt(store.commit(try complete(currentTicket))).output.occurrence.reference, oldTicket.reference)
    }

    func testElapsedAllDayUsesOriginalAbsoluteSlotAndEqualBoundariesLeaveNoGap() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let creation = try recurring(schedule: .elapsed(anchor: instant("2026-03-02T12:00:00Z"), everySeconds: 86_400,
            timing: .allDay(dayCount: 1)))
        let object = creation.input.definition.reference.object
        _ = try receipt(store.createRecurringTask(creation))
        let query = try range(2, 4)
        let before = try store.listTaskPlans(in: query, limit: 20).items
        XCTAssertEqual(before.count, 3)
        let atAnchor = "2026-03-03T12:00:00Z"
        let deleted = try receipt(store.commitTaskLifecycle(request(creation.input.definition.reference, recycled: true, at: atAnchor))).output
        let zeroWidth = try receipt(store.commitTaskLifecycle(request(deleted.definition.reference, recycled: false, at: atAnchor))).output
        XCTAssertEqual(try store.listTaskPlans(in: query, limit: 20).items.map(\.reference), before.map(\.reference))
        let archived = try receipt(store.commitTaskLifecycle(request(zeroWidth.definition.reference, recycled: true, at: atAnchor))).output
        _ = try receipt(store.commitTaskLifecycle(request(archived.definition.reference, recycled: false, at: "2026-03-03T13:00:00Z")))
        XCTAssertEqual(try store.listTaskPlans(in: query, limit: 20).items.map(\.reference), [before[0].reference, before[2].reference])
        XCTAssertEqual(try store.readTaskDefinitionContent(.definition(object)).document, creation.input.document)
    }

    func testCalendarIntervalWithNoRealStartRemainsUnresolvedBeforeAnyLifecycleChange() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let day = try CivilDate(year: 2009, month: 6, day: 19)
        let timing = try CalendarRecurrenceTiming.interval(start: .init(hour: 23, minute: 30),
            end: .init(hour: 0, minute: 30), endDayOffset: 1)
        let recurrence = try recurring(schedule: .calendar(anchor: day, pattern: .daily, timing: timing), zone: "Asia/Dhaka")
        _ = try receipt(store.createRecurringTask(recurrence))
        let query = try OccurrencePlanRange(dates: .singleDay(day), zone: .init("Asia/Dhaka"))
        let plans = try store.listTaskPlans(in: query, limit: 20)
        guard let row = plans.unresolved.first, case .unresolved(let plan) = row.plan else {
            return XCTFail("Expected an unresolved interval in the documented timezone gap")
        }
        XCTAssertTrue(plans.items.isEmpty)
        XCTAssertEqual(plan.problem, .noStartOnOriginalDay)
        XCTAssertEqual(plan.originalDay, day)
        XCTAssertNil(try recurrence.input.rule.originalStart(of: selection(row).slot))
    }

    func testLifecycleWitnessDamageCannotBeReadAsTheOriginalReceipt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let task = try seed(store, index: 0, title: "Witness")
        let archived = try receipt(store.commitTaskLifecycle(request(task.definition.reference, recycled: true,
            at: "2026-03-03T00:00:00Z"))).output
        let current = try receipt(store.commitTaskLifecycle(request(archived.definition.reference, recycled: false,
            at: "2026-03-04T00:00:00Z"))).output
        let state = try TaskAggregateExamples.state(task, command: .start)
        let witness = try XCTUnwrap(current.definition.lifecycle?.revision)
        let write = LocalTaskRequest(reference: ref(), mutation: state, lifecycleRevision: witness)
        let saved = try receipt(store.commit(write))
        _ = try receipt(store.commitTaskLifecycle(request(saved.output.definition.reference, recycled: true,
            at: "2026-03-05T00:00:00Z")))
        XCTAssertEqual(try store.resolve(write.reference), .alreadyCommitted(saved))
        let forged = LocalTaskRequest(reference: write.reference, mutation: state, lifecycleRevision: .fresh())
        let altered = try TaskAggregateCoding.encode(forged)
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET input=? WHERE request=?", arguments: [altered, write.reference.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolve(write.reference))
        XCTAssertThrowsError(try fixture.open())
    }

    func testPrimitiveCreateCannotImportARecoveredDefinitionWithoutItsLedger() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let task = try seed(store, index: 0, title: "Cannot import history")
        let archived = try receipt(store.commitTaskLifecycle(request(task.definition.reference, recycled: true,
            at: "2026-03-03T00:00:00Z"))).output
        let recovered = try receipt(store.commitTaskLifecycle(request(archived.definition.reference, recycled: false,
            at: "2026-03-04T00:00:00Z"))).output.definition
        let otherFixture = try TaskStoreExamples(), other = try otherFixture.open()
        defer { try? other.close() }
        let occurrence = try TaskOccurrence(definition: recovered, id: .fresh(), revision: .fresh())
        XCTAssertThrowsError(try other.createTask(recovered, occurrence: occurrence))
        XCTAssertNil(try other.readDefinition(recovered.reference.object))
        XCTAssertNil(try other.readOccurrence(occurrence.reference))
    }

    private func seed(_ store: TemporaryTaskStore, index: Int, title: String) throws -> TaskAggregateSnapshot {
        try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(TaskAggregateExamples.snapshot(index, title: title)))))
    }

    private func recurring(schedule: TaskRecurrenceRule.Schedule? = nil, zone: String = "UTC") throws -> TaskRecurrenceCreation {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Daily at nine", kind: .repeating)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init(zone),
            schedule: schedule ?? .calendar(anchor: day(2), pattern: .daily, timing: .point(.init(hour: 9, minute: 0))))
        return try .init(reference: ref(), input: .init(definition: definition, document: document, rule: rule))
    }

    private func complete(_ value: TaskRecurrenceSelection) throws -> LocalTaskRequest {
        let time = try instant("2026-03-02T12:00:00Z")
        return .init(reference: ref(), mutation: .state(.init(reference: value.reference, command: .complete,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()),
            fact: .init(occurredAt: .known(time), recordedAt: time, source: .user), recurrenceTarget: value)))
    }

    private func selection(_ row: TaskRecurrencePlanItem) throws -> TaskRecurrenceSelection {
        guard case .derived(_, let witness) = row else { throw TaskRecurrenceValidation.invalidSlot }
        return witness
    }

    private func request(_ expected: ObjectRevisionRef, recycled: Bool, at time: String) throws -> TaskLifecycleRequest {
        try .init(reference: ref(), expected: expected, revision: .fresh(), recycled: recycled, effectiveAt: instant(time))
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func day(_ value: Int) throws -> CivilDate { try .init(year: 2026, month: 3, day: value) }
    private func range(_ first: Int, _ last: Int) throws -> OccurrencePlanRange {
        try .init(dates: .init(start: day(first), inclusiveEnd: day(last)), zone: .init("UTC"))
    }
    private func instant(_ value: String) throws -> Instant { try .init(XCTUnwrap(ISO8601DateFormatter().date(from: value))) }
    private func receipt<T>(_ value: CommitOutcome<T>) throws -> CommitReceipt<T> {
        guard case .committed(let receipt) = value else {
            XCTFail("Expected a committed result: \(value)")
            throw TaskPersistenceError.unavailable
        }
        return receipt
    }
}

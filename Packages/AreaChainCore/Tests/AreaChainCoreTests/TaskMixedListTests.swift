import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskMixedListTests: XCTestCase {
    func testOneOrderedRowPerDefinitionPreservesZeroMultiplePausedEndedAndRecycled() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let zero = try recurring(2, in: store)
        let multiple = try recurring(4, in: store)
        let ended = try recurring(6, in: store)
        let recycled = try recurring(8, in: store)
        let first = try seed(1, in: store), last = try seed(5, in: store)
        let range = try OccurrencePlanRange(dates: .init(start: day(1), endExclusive: day(3)), zone: .init("UTC"))
        let scoped = try store.listTaskPlans(in: range, limit: 50)
        for item in scoped.items where item.reference.task == multiple {
            guard case .derived(_, let selection) = item else { return XCTFail("Expected an unmaterialized execution") }
            let edit = try TaskAggregateStateEdit(reference: selection.reference, command: .complete,
                context: .init(expectedRevision: .fresh(), newRevision: .fresh()), fact: DomainExamples.fact(500),
                recurrenceTarget: selection)
            _ = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.state(edit))))
        }
        try change(zero, edit: .pause, in: store)
        try change(ended, edit: .end, in: store)
        let content = try store.readTaskDefinitionContent(.definition(recycled))
        let request = try TaskLifecycleRequest(reference: identity(), expected: content.definition.reference, revision: .fresh(),
            recycled: true, effectiveAt: .init(.init(timeIntervalSinceReferenceDate: 1_000)))
        guard case .committed = try store.commitTaskLifecycle(request) else { return XCTFail("Expected recycle") }
        let before = try physicalCount(in: store)
        let rows = try all(.init(), in: store, limit: 2)
        XCTAssertEqual(rows.map(\.object), [first.definition.reference.object, zero, multiple, last.definition.reference.object, ended])
        XCTAssertEqual(rows.filter { $0.object == multiple }.count, 1)
        XCTAssertEqual(rows.first { $0.object == zero }?.recurrenceAvailability, .paused)
        XCTAssertEqual(rows.first { $0.object == ended }?.recurrenceAvailability, .ended)
        XCTAssertFalse(rows.contains { $0.object == recycled })
        XCTAssertEqual(try physicalCount(in: store), before)
        XCTAssertTrue(rows.contains(.oneTime(first)))
        let refs = try store.listTaskDefinitions(limit: 50, after: nil)
        XCTAssertTrue(refs.items.contains { $0.definition.reference.object == zero })
    }

    func testTagPriorityAndCursorRetainSnapshotIdentityAcrossPages() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        _ = try seed(1, in: store)
        let definition = try recurring(2, priority: .importantAndUrgent, in: store)
        _ = try recurring(3, in: store)
        let tag = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(20), revision: .fresh()), name: "Repeat")
        guard case .committed = try store.commitTag(.init(reference: identity(), mutation: .create(tag))) else {
            return XCTFail("Expected tag")
        }
        let edge = TagMembership(tag: tag.reference.object, member: .init(object: definition, kind: .task),
            id: .fresh(), revision: .fresh(), isLinked: true)
        let membership = TagMembershipEdit(tag: tag.reference, expectedRevision: nil, proposed: edge)
        guard case .committed = try store.commitTag(.init(reference: identity(), mutation: .membership(membership))) else {
            return XCTFail("Expected membership")
        }
        let query = TaskMixedListQuery(filter: .init(tags: .direct(tag.reference.object), priority: .p1))
        let page = try store.listTaskCatalog(query, limit: 1, after: nil, cancellation: .init())
        let cursor = try XCTUnwrap(page.next)
        XCTAssertEqual(page.items.map(\.object), [definition])
        XCTAssertEqual(page.evidence.filter, query.filter)
        XCTAssertThrowsError(try store.listTaskCatalog(.init(filter: .init(priority: .p1)), limit: 1, after: cursor, cancellation: .init()))
        XCTAssertThrowsError(try other.listTaskCatalog(query, limit: 1, after: cursor, cancellation: .init()))
        _ = try seed(4, in: other)
        XCTAssertThrowsError(try store.listTaskCatalog(query, limit: 1, after: cursor, cancellation: .init()))
        XCTAssertThrowsError(try store.verifyTaskListFilter(page.evidence))
        XCTAssertEqual(try all(query, in: store, limit: 1).map(\.object), [definition])
    }

    func testEmptyBoundedMixedPageStillHasContinuation() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        for index in 0..<512 { _ = try seed(index, in: store) }
        let last = try recurring(600, priority: .importantAndUrgent, in: store)
        let once = try seed(601, in: store)
        let noted = try setReminder(on: once.occurrence.reference, revision: once.occurrence.revision, in: store)
        let query = TaskMixedListQuery(filter: .init(priority: .p1))
        let initial = try store.listTaskCatalog(query, limit: 10, after: nil, cancellation: .init())
        XCTAssertTrue(initial.items.isEmpty)
        let cursor = try XCTUnwrap(initial.next)
        let second = try store.listTaskCatalog(query, limit: 10, after: cursor, cancellation: .init())
        XCTAssertEqual(second.items.map(\.object), [last])
        XCTAssertEqual(initial.evidence, second.evidence)
        XCTAssertNil(second.next)

        let reminders = TaskMixedListQuery(filter: .init(reminders: .set))
        let first = try store.listTaskCatalog(reminders, limit: 10, after: nil, cancellation: .init())
        XCTAssertTrue(first.items.isEmpty)
        let remainder = try store.listTaskCatalog(reminders, limit: 10, after: XCTUnwrap(first.next), cancellation: .init())
        XCTAssertEqual(remainder.items, [.oneTime(noted)])
        XCTAssertEqual(remainder.evidence, first.evidence)
        XCTAssertNil(remainder.next)
    }

    func testReminderFilteredMixedListExcludesDefinitionsButTheRangeQualifiesEachSavedExecution() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let without = try seed(1, in: store)
        let zero = try recurring(2, in: store)
        let twice = try recurring(3, in: store)
        let once = try seed(4, in: store)
        let with = try setReminder(on: once.occurrence.reference, revision: once.occurrence.revision, in: store)
        let range = try OccurrencePlanRange(dates: .init(start: day(1), endExclusive: day(3)), zone: .init("UTC"))
        let virtual = try store.listTaskPlans(in: range, limit: 20).items.filter { $0.reference.task == twice }
        XCTAssertEqual(virtual.count, 2)
        guard case .derived(_, let first) = try XCTUnwrap(virtual.first),
              case .derived(_, let second) = try XCTUnwrap(virtual.last) else { return XCTFail("Expected virtual selections") }
        _ = try setReminder(on: first.reference, selection: first, in: store)
        let edit = try TaskAggregateStateEdit(reference: second.reference, command: .complete,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), fact: DomainExamples.fact(500),
            recurrenceTarget: second)
        let other = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.state(edit))))
        XCTAssertTrue(other.occurrence.timing.reminders.isEmpty)
        let physical = try physicalCount(in: store)

        let set = TaskListFilter(reminders: .set), unset = TaskListFilter(reminders: .unset)
        XCTAssertEqual(try all(.init(filter: set), in: store, limit: 1), [.oneTime(with)])
        XCTAssertEqual(try all(.init(filter: unset), in: store, limit: 1), [.oneTime(without)])
        XCTAssertEqual(try all(.init(), in: store, limit: 2).compactMap { $0.repeatingCandidate?.content.object }, [zero, twice])
        for (filter, expected) in [(set, first.reference), (unset, second.reference)] {
            let page = try store.listTaskPlans(in: range, filter: filter, limit: 20, after: nil, cancellation: .init())
            XCTAssertEqual(page.items.map(\.reference).filter { $0.task == twice }, [expected])
            XCTAssertNotNil(try store.readTask(expected))
        }
        XCTAssertEqual(try physicalCount(in: store), physical)
    }

    private func all(_ query: TaskMixedListQuery, in store: TemporaryTaskStore, limit: Int) throws -> [TaskMixedListItem] {
        var next: TaskMixedListCursor?, rows: [TaskMixedListItem] = []
        for _ in 0..<20 {
            let page = try store.listTaskCatalog(query, limit: limit, after: next, cancellation: .init())
            rows += page.items
            guard let continuation = page.next else { return rows }
            XCTAssertNotEqual(continuation, next)
            next = continuation
        }
        XCTFail("Expected completed catalogue")
        return rows
    }

    private func seed(_ index: Int, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let value = try TaskAggregateExamples.snapshot(index)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(value))))
    }

    private func setReminder(on reference: OccurrenceRef, revision: ObjectRevision = .fresh(),
                             selection: TaskRecurrenceSelection? = nil, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let reminder = try Instant(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let edit = TaskRemindersEdit(reference: reference, context: .init(expectedRevision: revision, newRevision: .fresh()),
            reminders: [reminder], recurrenceTarget: selection)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.reminders(edit))))
    }

    private func recurring(_ index: Int, priority: TaskPriority = .unmarked, in store: TemporaryTaskStore) throws -> ObjectRef {
        let object = DomainExamples.numberedObject(index)
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Repeat \(index)",
            kind: .repeating, priority: priority)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: day(1), pattern: .daily, timing: .allDay(dayCount: 1)), endExclusive: .civilDay(day(10)))
        let request = try TaskRecurrenceCreation(reference: identity(), input: .init(definition: definition, document: document, rule: rule))
        guard case .committed = try store.createRecurringTask(request) else { throw TaskPersistenceError.unavailable }
        return object
    }

    private func change(_ object: ObjectRef, edit: TaskRecurrenceChange.Edit, in store: TemporaryTaskStore) throws {
        let head = try store.readRecurringTask(.definition(object))
        let request = try TaskRecurrenceChange(reference: identity(), task: object, expected: head.commit,
            boundary: .init(track: head.rule.track, coordinate: .civil(day(4))), edit: edit)
        guard case .committed = try store.changeRecurringTask(request) else { throw TaskPersistenceError.unavailable }
    }

    private func day(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 1, day: day) }
    private func identity() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }

    private func physicalCount(in store: TemporaryTaskStore) throws -> Int {
        try store.taskDefinitionStore.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM occurrences") ?? 0 }
    }
}

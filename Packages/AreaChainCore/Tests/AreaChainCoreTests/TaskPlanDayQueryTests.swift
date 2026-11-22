import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskPlanDayQueryTests: XCTestCase {
    func testQueriesActualOccurrencesAcrossPagesAndSkipsUnsupportedDefinitions() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let query = try selection(), day = query.day
        let start = try XCTUnwrap(query.instantSpans.first?.lowerBound)
        let sameTime = OccurrencePlan.point(.init(instant: start, timeZone: query.zone))
        let original = try add(3, plan: sameTime, to: store)
        let second = try TaskOccurrence(definition: original.definition, id: .fresh(), revision: .fresh(), timing: .init(plan: sameTime))
        try append(second, to: store)
        let allDay = try add(4, plan: .allDay(.singleDay(day)), to: store)
        let closed = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(allDay, command: .complete))))
        try addPrimitive(0, kind: .repeating, timing: .init(plan: sameTime), to: store)
        try addPrimitive(1, kind: .oneTime, timing: .init(deadline: .instant(start)), to: store)
        try addPrimitive(2, kind: .oneTime, timing: .init(plan: .allDay(.singleDay(day.nextDay()))), to: store)
        let timed = try add(5, plan: .interval(.init(start: start, endExclusive: DomainExamples.instant(start.value.timeIntervalSince1970 + 400),
            timeZone: query.zone)), to: store)

        let firstPage = try store.listTasks(plannedOn: query, limit: 2)
        let next = try XCTUnwrap(firstPage.next)
        let secondPage = try store.listTasks(plannedOn: query, limit: 2, after: next)
        let occurrenceRefs = [original.occurrence.reference, second.reference].sorted {
            $0.occurrence.rawValue.uuidString < $1.occurrence.rawValue.uuidString
        }
        XCTAssertEqual(firstPage.items.map(\.occurrence.reference), occurrenceRefs)
        XCTAssertEqual(firstPage.items.map(\.document), [original.document, original.document])
        XCTAssertEqual(try store.readTask(second.reference)?.occurrence, second)
        XCTAssertEqual(secondPage.items, [closed, timed])
        XCTAssertNil(secondPage.next)
    }

    func testCursorRejectsWrongQueryLibraryConnectionAndBothKindsOfWrite() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let query = try selection(), plan = OccurrencePlan.allDay(try .singleDay(query.day))
        for index in 0..<3 { _ = try add(index, plan: plan, to: first) }
        let original = try XCTUnwrap(first.listTasks(plannedOn: query, limit: 1).next)
        for wrong in [try selection(day: query.day.nextDay()), try selection(zone: "Asia/Shanghai")] {
            XCTAssertThrowsError(try first.listTasks(plannedOn: wrong, limit: 1, after: original)) {
                XCTAssertEqual($0 as? TaskPlanDayQueryError, .cursorMismatch)
            }
        }
        let foreign = TaskPlanDayListCursor(query: query, position: .init(task: .init(library: .fresh(), object: original.position.task.object),
            occurrence: original.position.occurrence), stamp: original.stamp)
        XCTAssertThrowsError(try first.listTasks(plannedOn: query, limit: 1, after: foreign)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
        try assertStale(original, in: second)
        _ = try add(4, plan: .unscheduled, to: second)
        try assertStale(original, in: first)
        let afterExternal = try XCTUnwrap(first.listTasks(plannedOn: query, limit: 1).next)
        _ = try add(5, plan: .unscheduled, to: first)
        try assertStale(afterExternal, in: first)
        let beforeClose = try XCTUnwrap(first.listTasks(plannedOn: query, limit: 1).next)
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        try assertStale(beforeClose, in: reopened)
        XCTAssertEqual(try reopened.listTasks(plannedOn: query, limit: 10).items.count, 3)
    }

    private func selection(day: CivilDate? = nil, zone: String = "UTC") throws -> OccurrencePlanDay {
        try .init(day: day ?? CivilDate(year: 2026, month: 3, day: 8), zone: .init(zone))
    }

    private func assertStale(_ cursor: TaskPlanDayListCursor, in store: TemporaryTaskStore) throws {
        XCTAssertThrowsError(try store.listTasks(plannedOn: cursor.query, limit: 1, after: cursor)) {
            XCTAssertEqual($0 as? TaskPlanDayQueryError, .staleCursor)
        }
    }

    private func add(_ index: Int, plan: OccurrencePlan, to store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let seed = try TaskAggregateExamples.snapshot(index)
        let occurrence = try TaskOccurrence(definition: seed.definition, id: seed.occurrence.reference.occurrence,
            revision: seed.occurrence.revision, timing: .init(plan: plan))
        let aggregate = try TaskAggregateSnapshot(definition: seed.definition, occurrence: occurrence, document: seed.document)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(aggregate))))
    }

    private func addPrimitive(_ index: Int, kind: TaskDefinition.Kind, timing: OccurrenceTiming, to store: TemporaryTaskStore) throws {
        let definition = try DomainExamples.definition(object: DomainExamples.numberedObject(index), kind: kind)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh(), timing: timing)
        try store.createTask(definition, occurrence: occurrence)
    }

    private func append(_ occurrence: TaskOccurrence, to store: TemporaryTaskStore) throws {
        try store.queue.write { db in
            let ref = occurrence.reference
            try db.execute(sql: "INSERT INTO occurrences(library,task,occurrence,revision,payload) VALUES (?,?,?,?,?)",
                arguments: [ref.task.library.rawValue.uuidString, ref.task.object.rawValue.uuidString,
                    ref.occurrence.rawValue.uuidString, occurrence.revision.rawValue.uuidString, TaskSnapshotCoding.encode(occurrence)])
            try OccurrenceRevisionHistory.reserve(occurrence, in: db)
        }
    }
}

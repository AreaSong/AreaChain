import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskStoreLifecycleTests: XCTestCase {
    func testSubmicrosecondFactAndTimingValuesRoundTripExactly() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let occurred = try Instant(Date(timeIntervalSinceReferenceDate: 0.000000123456))
        let recorded = try Instant(Date(timeIntervalSinceReferenceDate: 0.000001234567))
        let definition = try DomainExamples.definition()
        let timing = OccurrenceTiming(plan: .point(.init(instant: occurred, timeZone: try PlanningTimeZone("UTC"))),
            deadline: .instant(recorded), reminders: [occurred, recorded])
        let original = try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID,
                                         revision: DomainExamples.initialRevision, timing: timing)
        try store.createTask(definition, occurrence: original)
        let completed = try store.applyOccurrence(original.reference, command: .complete, context: DomainExamples.edit(),
            fact: .init(occurredAt: .known(occurred), recordedAt: recorded, source: .user)).occurrence
        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        let read = try XCTUnwrap(reopened.readOccurrence(original.reference))
        XCTAssertEqual(read, completed)
        XCTAssertEqual(read.timing.reminders[0].value.timeIntervalSinceReferenceDate, 0.000000123456)
        XCTAssertEqual(read.facts[0].time.recordedAt.value.timeIntervalSinceReferenceDate, 0.000001234567)
    }

    func testAllTimingShapesAndLiteralUnicodePersistAcrossClosedConnections() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let zone = try PlanningTimeZone("Asia/Shanghai")
        let date = try CivilDate(year: 2026, month: 11, day: 8)
        let plans: [OccurrencePlan] = [.unscheduled, .allDay(try .singleDay(date)),
            .point(try .init(instant: DomainExamples.instant(100), timeZone: zone)),
            .interval(try .init(start: DomainExamples.instant(100), endExclusive: DomainExamples.instant(500), timeZone: zone))]
        var expected: [TaskOccurrence] = []
        for (index, plan) in plans.enumerated() {
            let definition = try TaskDefinition(reference: .init(object: DomainExamples.numberedObject(index), revision: DomainExamples.taskRevision),
                title: " 多语言🙂\n字面 /task complete | > // ", kind: .oneTime)
            let deadline: OccurrenceDeadline? = index == 0 ? nil : index == 1 ? .date(date, timeZone: zone) : .instant(try DomainExamples.instant(900))
            let timing = try OccurrenceTiming(plan: plan, deadline: deadline, reminders: [DomainExamples.instant(20), DomainExamples.instant(80)])
            let occurrence = try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID,
                revision: DomainExamples.initialRevision, timing: timing)
            try store.createTask(definition, occurrence: occurrence)
            expected.append(occurrence)
        }
        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        for occurrence in expected {
            XCTAssertEqual(try reopened.readOccurrence(occurrence.reference), occurrence)
            XCTAssertEqual(try reopened.readDefinition(occurrence.reference.task)?.title, " 多语言🙂\n字面 /task complete | > // ")
        }
    }

    func testCreateCompleteCloseReopenAndReopenOccurrencePreserveFacts() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let original = try fixture.seed(store)
        let completed = try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(200, unknown: true)).occurrence
        XCTAssertEqual(completed.state, .completed)
        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(original.reference), completed)
        let result = try reopened.applyOccurrence(original.reference, command: .reopen,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision), fact: DomainExamples.fact(300))
        XCTAssertEqual(result.occurrence.state, .pending)
        XCTAssertEqual(result.occurrence.facts.map(\.command), [.complete, .reopen])
        XCTAssertEqual(result.occurrence.facts[0].time.occurredAt, .unknown)
        XCTAssertEqual(try reopened.readOccurrence(original.reference), result.occurrence)
    }

    func testDefinitionCASDoesNotRewriteHistoricalOccurrenceBasis() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let occurrence = try fixture.seed(store)
        let replacement = try TaskDefinition(reference: .init(object: ContractExamples.task, revision: DomainExamples.changedRevision),
            title: " 新标题\nUnicode🙂 ", kind: .repeating, availability: .paused)
        try store.updateDefinition(replacement, expectedRevision: DomainExamples.taskRevision)
        XCTAssertEqual(try store.readDefinition(ContractExamples.task), replacement)
        XCTAssertEqual(try store.readOccurrence(occurrence.reference), occurrence)
        XCTAssertThrowsError(try store.updateDefinition(replacement, expectedRevision: DomainExamples.taskRevision)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        XCTAssertEqual(try store.readDefinition(ContractExamples.task)?.title, " 新标题\nUnicode🙂 ")
    }

    func testRepeatedCompletionReturnsNoChangeWithoutRewritingStoredTime() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let completed = try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(200)).occurrence
        XCTAssertEqual(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
            fact: DomainExamples.fact(900)), .noChange(completed))
        XCTAssertEqual(try store.readOccurrence(original.reference), completed)
    }

    func testSQLiteRuntimeAndConnectionPragmasAreActuallyQueried() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        try store.queue.read { connection in
            let version = try XCTUnwrap(String.fetchOne(connection, sql: "SELECT sqlite_version()"))
            let options = try String.fetchAll(connection, sql: "PRAGMA compile_options")
            let journal = try XCTUnwrap(String.fetchOne(connection, sql: "PRAGMA journal_mode"))
            let foreignKeys = try XCTUnwrap(Int.fetchOne(connection, sql: "PRAGMA foreign_keys"))
            let synchronous = try XCTUnwrap(Int.fetchOne(connection, sql: "PRAGMA synchronous"))
            let busyTimeout = try XCTUnwrap(Int.fetchOne(connection, sql: "PRAGMA busy_timeout"))
            let diagnostic = "SQLite candidate runtime=\(version) foreign_keys=\(foreignKeys) journal=\(journal) synchronous=\(synchronous) busy_timeout=\(busyTimeout) compile_options=\(options.sorted().joined(separator: ","))\n"
            try FileHandle.standardError.write(contentsOf: Data(diagnostic.utf8))
            XCTAssertFalse(version.isEmpty)
            XCTAssertFalse(options.isEmpty)
            XCTAssertEqual(journal, "wal")
            XCTAssertEqual(foreignKeys, 1)
            XCTAssertEqual(synchronous, 2)
            XCTAssertEqual(busyTimeout, 3_000)
            XCTAssertFalse(connection.configuration.publicStatementArguments)
        }
    }
}

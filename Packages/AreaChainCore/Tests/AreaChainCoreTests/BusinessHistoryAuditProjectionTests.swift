import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

final class BusinessHistoryAuditProjectionTests: XCTestCase {
    func testHistoryReadAndStateRestorationReuseOnlyTheirOwnPreWriteProjection() throws {
        let fixture = try TaskStoreExamples(), trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        let (original, complete, finished) = try seedCompletion(store)

        let start = trace.snapshot.entries.count
        let history = try store.readBusinessHistory()
        assertScans(trace, after: start, count: 1)
        XCTAssertEqual(history, try independentProjection(fixture))

        let undo = try command(.undo, in: history, time: 700)
        let undoStart = trace.snapshot.entries.count
        let undone = try applied(undo, in: store)
        assertScans(trace, after: undoStart, count: 2)
        XCTAssertEqual(undone.occurrence.effectiveState, original.occurrence.effectiveState)
        let afterUndo = try store.readBusinessHistory()
        XCTAssertEqual(afterUndo, try independentProjection(fixture))

        let redo = try command(.redo, in: afterUndo, time: 800)
        let redoStart = trace.snapshot.entries.count
        let redone = try applied(redo, in: store)
        assertScans(trace, after: redoStart, count: 2)
        XCTAssertEqual(redone.occurrence.effectiveState, finished.occurrence.effectiveState)
        XCTAssertEqual(redone.occurrence.facts.dropLast(2), finished.occurrence.facts[...])
        XCTAssertEqual(redone.occurrence.facts.suffix(2).map(\.time.recordedAt), [undo.time, redo.time])
        XCTAssertEqual(redone.occurrence.facts.suffix(2).compactMap { $0.restoration?.original }, [complete.reference, complete.reference])
        XCTAssertEqual(redone.definition, original.definition)
        XCTAssertEqual(redone.document, original.document)

        let final = try store.readBusinessHistory()
        XCTAssertEqual(final, try independentProjection(fixture))
        let receipt = try XCTUnwrap(store.resolveBusinessHistory(undo.reference))
        XCTAssertEqual(try store.commitBusinessHistory(undo), receipt)
        XCTAssertEqual(try store.readTask(original.occurrence.reference), redone)
        XCTAssertEqual(try store.readBusinessHistory(), final)
        XCTAssertFalse(store.auditSnapshot.connectionExposed)
    }

    func testExternalWriteInvalidatesCandidateAndLaterAuditCorruptionBlocksReadAndWrite() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), second = try fixture.open()
        defer { try? store.close(); try? second.close() }
        let (_, _, finished) = try seedCompletion(store)
        let stale = try command(.undo, in: store.readBusinessHistory(), time: 700)
        let other = try TaskAggregateExamples.snapshot(2)
        XCTAssertEqual(try TaskAggregateExamples.output(second.commit(TaskAggregateExamples.request(.create(other)))), other)
        XCTAssertEqual(try store.commitBusinessHistory(stale), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveBusinessHistory(stale.reference))
        XCTAssertEqual(try store.readTask(finished.occurrence.reference), finished)
        let counts = try storedCounts(second)

        try second.queue.write { try $0.execute(sql: "UPDATE store_scope SET pipeline_head=1") }
        XCTAssertEqual(try independentProjection(fixture).total, counts.effects)
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.commitBusinessHistory(stale)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try storedCounts(second).effects, counts.effects)
        XCTAssertEqual(try storedCounts(second).requests, counts.requests)
    }

    func testLaterPostWriteAuditFailureRollsBackAndAllowsExactRetry() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (original, _, finished) = try seedCompletion(store)
        let history = try store.readBusinessHistory(), undo = try command(.undo, in: history, time: 700)
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER damage_pipeline_head AFTER INSERT ON main.requests
                BEGIN UPDATE store_scope SET pipeline_head=1; END
                """)
        }
        XCTAssertThrowsError(try store.commitBusinessHistory(undo)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try store.readBusinessHistory(), history)
        XCTAssertEqual(try store.readTask(finished.occurrence.reference), finished)
        XCTAssertNil(try store.resolveBusinessHistory(undo.reference))
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER damage_pipeline_head") }
        XCTAssertEqual(try applied(undo, in: store).occurrence.effectiveState, original.occurrence.effectiveState)
    }

    func testCancellationAfterProjectionDoesNotDeliverItAndFreshReadSucceeds() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try seedCompletion(store)
        let cancellation = ContentSearchCancellation()
        try store.queue.read { db in
            db.trace { event in
                if case .statement(let statement) = event, statement.sql == "SELECT pipeline_head FROM store_scope" {
                    cancellation.cancel()
                }
            }
            defer { db.trace(nil) }
            var delivered = false
            XCTAssertThrowsError(try TaskStoreSchema.withValidatedHistory(db, scope: DomainExamples.scope, cancellation: cancellation) { _ in
                delivered = true
            }) { XCTAssertEqual($0 as? ContentSearchError, .cancelled) }
            XCTAssertFalse(delivered)
            XCTAssertTrue(cancellation.isCancelled)
        }
        XCTAssertEqual(try store.readBusinessHistory(), try independentProjection(fixture))
    }

    private func assertScans(_ trace: SQLAuditTrace, after start: Int, count: Int, line: UInt = #line) {
        let snapshot = trace.snapshot
        XCTAssertFalse(snapshot.truncated, line: line)
        let queries = snapshot.entries.dropFirst(start).map(\.sql)
        XCTAssertEqual(queries.filter { $0 == "SELECT * FROM business_effects ORDER BY ordinal" }.count, count, line: line)
        XCTAssertEqual(queries.filter { $0 == "PRAGMA foreign_key_check" }.count, count, line: line)
    }

    private func independentProjection(_ fixture: TaskStoreExamples) throws -> BusinessHistorySnapshot {
        var configuration = Configuration()
        configuration.readonly = true
        let connection = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? connection.close() }
        return try connection.read { try BusinessEffectLedger.project($0, scope: DomainExamples.scope).snapshot }
    }

    private func seedCompletion(_ store: TemporaryTaskStore) throws -> (TaskAggregateSnapshot, LocalTaskRequest, TaskAggregateSnapshot) {
        let original = try TaskAggregateExamples.snapshot(1)
        _ = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(original))))
        let complete = TaskAggregateExamples.request(try TaskAggregateExamples.state(original, command: .complete))
        return (original, complete, try TaskAggregateExamples.output(store.commit(complete)))
    }

    private func command(_ direction: BusinessHistoryDirection, in history: BusinessHistorySnapshot, time: Double) throws -> BusinessHistoryCommand {
        guard case .ready(let candidate) = history.availability(direction) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()),
            direction: direction, candidate: candidate, newRevision: .fresh(), time: DomainExamples.instant(time))
    }

    private func applied(_ command: BusinessHistoryCommand, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        guard case .committed(let receipt) = try store.commitBusinessHistory(command),
              case .occurrence(let result) = receipt.output.output else { throw TaskPersistenceError.corruptRecord }
        return result
    }

    private func storedCounts(_ store: TemporaryTaskStore) throws -> (requests: Int, effects: Int) {
        try store.queue.read { db in
            (try XCTUnwrap(Int.fetchOne(db, sql: "SELECT count(*) FROM requests")),
             try XCTUnwrap(Int.fetchOne(db, sql: "SELECT count(*) FROM business_effects")))
        }
    }
}

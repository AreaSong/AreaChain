import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class RequestEvidenceAuditTests: XCTestCase {
    func testFullAuditReusesTaskAndRecordRowsAndHistoryStillReadsOriginalRequests() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let task = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot(20)))
        let record = try recordRequest()
        _ = try TaskAggregateExamples.output(store.commit(task))
        _ = try RecordPersistenceExamples.output(store.commitRecord(record))
        let before = try store.readBusinessHistory()
        try store.queue.read { db in
            var requestReads = 0
            db.trace { event in
                if case .statement(let statement) = event, statement.sql.hasPrefix("SELECT * FROM requests WHERE library = ?") {
                    requestReads += 1
                }
            }
            defer { db.trace(nil) }
            try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope)
            XCTAssertEqual(requestReads, 0)
            XCTAssertEqual(try BusinessEffectLedger.project(db, scope: DomainExamples.scope).snapshot, before)
            XCTAssertEqual(requestReads, 2)
        }
        XCTAssertEqual(before.events.compactMap(\.request), [record.reference, task.reference])
    }

    func testExternalRequestChangesCannotReuseEarlierAuditEvidence() throws {
        for change in ["kind", "output", "invocation", "library"] {
            let fixture = try TaskStoreExamples(), store = try fixture.open()
            let record = try recordRequest()
            _ = try RecordPersistenceExamples.output(store.commitRecord(record))
            let competing = try DatabaseQueue(path: fixture.url.path)
            defer { try? store.close(); try? competing.close() }
            try competing.write { db in
                switch change {
                case "kind": try db.execute(sql: "UPDATE requests SET kind='task'")
                case "output": try db.execute(sql: "UPDATE requests SET output=x'00'")
                case "invocation":
                    try db.execute(sql: "UPDATE requests SET invocation=?", arguments: [InvocationID.fresh().rawValue.uuidString])
                default:
                    let foreign = LocalRecordRequest(reference: .init(library: .fresh(), invocation: record.reference.invocation,
                        request: record.reference.request), mutation: record.mutation)
                    try db.execute(sql: "UPDATE requests SET input=?", arguments: [RecordSnapshotCoding.encode(foreign)])
                }
            }
            let task = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot(20)))
            XCTAssertThrowsError(try store.commit(task)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            try competing.read { db in
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM requests"), 1)
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks"), 0)
            }
            try store.close()
            XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        }
    }

    func testPostWriteAuditCannotReuseBeforeWriteEvidence() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let request = try recordRequest()
        let saved = try RecordPersistenceExamples.output(store.commitRecord(request))
        let before = try store.readBusinessHistory()
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER damage_request AFTER INSERT ON main.tasks BEGIN
                    UPDATE requests SET output=x'00' WHERE kind='record';
                END
                """)
        }
        let task = try TaskAggregateExamples.snapshot(20)
        XCTAssertThrowsError(try store.createTask(task.definition, occurrence: task.occurrence)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertNil(try store.readDefinition(task.definition.reference.object))
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertEqual(try RecordPersistenceExamples.output(XCTUnwrap(store.resolveRecord(request.reference))), saved)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER damage_request") }
        try store.createTask(task.definition, occurrence: task.occurrence)
        XCTAssertEqual(try store.readDefinition(task.definition.reference.object), task.definition)
    }

    func testCancellationAtEffectProjectionLeavesNextReadIndependent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try RecordPersistenceExamples.output(store.commitRecord(recordRequest()))
        let cancellation = ContentSearchCancellation()
        try store.queue.read { db in
            db.trace { event in
                if case .statement(let statement) = event, statement.sql == "SELECT * FROM business_effects ORDER BY ordinal" {
                    cancellation.cancel()
                }
            }
            defer { db.trace(nil) }
            XCTAssertThrowsError(try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope, cancellation: cancellation)) {
                XCTAssertEqual($0 as? ContentSearchError, .cancelled)
            }
            XCTAssertTrue(cancellation.isCancelled)
            try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope, cancellation: .init())
        }
        XCTAssertEqual(try store.readBusinessHistory().events.count, 1)
    }

    private func recordRequest() throws -> LocalRecordRequest {
        try RecordPersistenceExamples.operation(.create(RecordPersistenceExamples.snapshot(21)))
    }
}

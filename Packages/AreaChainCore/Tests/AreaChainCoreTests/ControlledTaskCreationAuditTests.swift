import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ControlledTaskCreationAuditTests: XCTestCase {
    func testFullAggregateCreationMatchesIndependentFullAuditAndWritesTenPhysicalRows() throws {
        let fastFixture = try TaskStoreExamples(), fullFixture = try TaskStoreExamples(), trace = SQLAuditTrace()
        let fast = try TemporaryTaskStore(temporaryRoot: fastFixture.root, scope: DomainExamples.scope, auditTrace: trace)
        let full = try fullFixture.open()
        defer { try? fast.close(); try? full.close() }
        _ = full.queue
        let first = try snapshot(1), later = try snapshot(2, reference: first.document.version)
        let requests = [TaskAggregateExamples.request(.create(first)), TaskAggregateExamples.request(.create(later))]
        var fastIDs: [CommitID: CommitRequestRef] = [:], fullIDs: [CommitID: CommitRequestRef] = [:]
        for (index, request) in requests.enumerated() {
            let start = trace.snapshot.entries.count
            let matched = try saved(fast.commit(request)), oracle = try saved(full.commit(request))
            XCTAssertEqual(matched.output, oracle.output)
            XCTAssertEqual(matched.output, index == 0 ? first : later)
            XCTAssertEqual(matched.request, request.reference); XCTAssertEqual(oracle.request, request.reference)
            XCTAssertNotEqual(matched.commit, oracle.commit)
            fastIDs[matched.commit] = matched.request; fullIDs[oracle.commit] = oracle.request
            let statements = trace.snapshot.entries.dropFirst(start).map(\.sql)
            XCTAssertEqual(statements.filter { $0.hasPrefix("INSERT ") || $0.hasPrefix("UPDATE ") }.count, 10)
            XCTAssertEqual(statements.filter { $0 == "PRAGMA foreign_key_check" }.count, index == 0 ? 2 : 0)
            XCTAssertEqual(statements.filter { $0 == "SELECT * FROM business_effects ORDER BY ordinal" }.count, index == 0 ? 2 : 0)
        }
        assertCounts(fast, full: 2, controlled: 1)
        assertCounts(full, full: 4, controlled: 0)
        XCTAssertFalse(trace.snapshot.truncated)
        XCTAssertFalse(fast.auditSnapshot.connectionExposed)
        XCTAssertEqual(try AggregateWriteAuditOracle.taskFacts(fastFixture, commits: fastIDs),
                       try AggregateWriteAuditOracle.taskFacts(fullFixture, commits: fullIDs))
        try AggregateWriteAuditOracle.audit(fastFixture)
        let request = requests[1]
        let stored = try XCTUnwrap(fast.resolve(request.reference))
        XCTAssertEqual(try fast.commit(request), stored)
        XCTAssertEqual(try fast.readTask(later.occurrence.reference), later)
        XCTAssertEqual(try fast.readBacklinks(to: first.definition.reference.object), later.document.relations)
        assertCounts(fast, full: 4, controlled: 1)
    }

    func testPrimitiveRecordAndTaskCreationDoNotShareDeltaQualifications() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try store.commit(create(1)); _ = try store.commit(create(2))
        assertCounts(store, full: 2, controlled: 1)
        XCTAssertTrue(store.auditSnapshot.hasTaskCreationStamp)
        XCTAssertFalse(store.auditSnapshot.hasOrdinaryRecordStamp)
        let one = try RecordPersistenceExamples.snapshot(100), two = try RecordPersistenceExamples.snapshot(101)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(one)))
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(two)))
        XCTAssertEqual(store.recordWriteAuditCounts.full, 2)
        XCTAssertEqual(store.recordWriteAuditCounts.verifiedAfter, 1)
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        _ = try store.commit(create(3)); _ = try store.commit(create(4))
        assertCounts(store, full: 4, controlled: 2)
        let primitive = try snapshot(200), baseline = store.auditSnapshot.fullAudits
        try store.createTask(primitive.definition, occurrence: primitive.occurrence)
        XCTAssertEqual(store.auditSnapshot.fullAudits, baseline + 1)
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        _ = try store.commit(create(5))
        assertCounts(store, full: 6, controlled: 2)
        _ = store.queue
        _ = try store.commit(create(6))
        assertCounts(store, full: 8, controlled: 2)
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        try store.close()
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        XCTAssertThrowsError(try store.commit(create(7)))
    }

    func testOrdinaryIdentityReadAndReferenceFailuresPreserveOriginalResults() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let initial = try snapshot(1)
        _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
        let request = try create(2)
        let foreign = LocalTaskRequest(reference: .init(library: .fresh(), invocation: .fresh(), request: .fresh()),
            mutation: request.mutation)
        XCTAssertEqual(try store.commit(foreign), .rejected(.scopeMismatch))
        XCTAssertTrue(store.auditSnapshot.hasTaskCreationStamp)
        let invalid = try snapshot(2, reference: .init(object: initial.definition.reference.object, contentRevision: .fresh()))
        let unavailable = TaskAggregateExamples.request(.create(invalid))
        XCTAssertEqual(try store.commit(unavailable), .rejected(.referenceUnavailable))
        XCTAssertNil(try store.resolve(unavailable.reference))
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        assertCounts(store, full: 2, controlled: 0, reused: 1)

        let record = try RecordPersistenceExamples.snapshot(20)
        let saveRecord = RecordPersistenceExamples.operation(.create(record))
        _ = try store.commitRecord(saveRecord)
        _ = try store.commit(create(3))
        let wrong = LocalTaskRequest(reference: saveRecord.reference, mutation: request.mutation)
        XCTAssertEqual(try store.commit(wrong), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolve(wrong.reference), .rejected(.requestIdentityMismatch))
        XCTAssertNil(try store.readDefinition(request.mutation.target.task))
    }

    func testUnrelatedCommitUnknownSchemaAndLateTriggerNeverUseCreationQualification() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try store.commit(create(1))
        let other = try fixture.open()
        _ = try other.commit(create(2))
        try other.close()
        _ = try store.commit(create(3))
        assertCounts(store, full: 4, controlled: 0)
        try fixture.sql("CREATE INDEX extra_task_revision ON tasks(revision)")
        _ = try store.commit(create(4))
        assertCounts(store, full: 6, controlled: 0)
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        try fixture.sql("DROP INDEX extra_task_revision")
        try fixture.sql("PRAGMA application_id=33")
        _ = try store.commit(create(5))
        assertCounts(store, full: 8, controlled: 0)
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        try fixture.sql("PRAGMA application_id=0")
        _ = try store.commit(create(6))
        let next = try create(7), before = try store.readBusinessHistory()
        try fixture.sql("""
            CREATE TRIGGER append_fault AFTER INSERT ON requests
            BEGIN UPDATE store_scope SET pipeline_head=1; END
            """)
        XCTAssertThrowsError(try store.commit(next)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertNil(try store.resolve(next.reference))
        XCTAssertNil(try store.readDefinition(next.mutation.target.task))
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        try fixture.sql("DROP TRIGGER append_fault")
        _ = try saved(store.commit(next))
        try AggregateWriteAuditOracle.audit(fixture)
    }

    func testLateAuditCancellationAndObservedCorruptionRevokeButScanCancellationDoesNot() throws {
        let fixture = try TaskStoreExamples(), trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        _ = try store.commit(create(1))
        XCTAssertNil(try store.readTask(.init(task: DomainExamples.numberedObject(99), occurrence: .fresh())))
        XCTAssertTrue(store.auditSnapshot.hasTaskCreationStamp)
        let request = ContentSearchRequest(query: ContentSearchExamples.query())
        let during = ContentSearchCancellation()
        trace.observe { entry in
            if entry.sql == "SELECT pipeline_head FROM store_scope" { during.cancel() }
        }
        XCTAssertEqual(try store.search(request, cancellation: during).status, .cancelled)
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        trace.observe(nil)
        _ = try store.commit(create(2))
        assertCounts(store, full: 4, controlled: 0)
        let after = ContentSearchCancellation()
        trace.observe { entry in
            if entry.sql.hasPrefix("SELECT o.library,o.object,o.kind FROM objects o LEFT JOIN collections c") { after.cancel() }
        }
        XCTAssertEqual(try store.search(request, cancellation: after).status, .cancelled)
        XCTAssertTrue(store.auditSnapshot.hasTaskCreationStamp)
        trace.observe(nil)
        _ = try store.commit(create(3))
        assertCounts(store, full: 4, controlled: 1)
        try fixture.sql("UPDATE store_scope SET pipeline_head=1")
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
    }

    func testBusyCommitRevokesAndRetryKeepsSameIdentity() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.05, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? store.close(); try? reader.close() }
        _ = try store.commit(create(1))
        let next = try create(2)
        try reader.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM tasks"), 1)
            XCTAssertEqual(try store.commit(next), .indeterminate(next.reference))
            assertCounts(store, full: 2, controlled: 1)
            XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        }
        XCTAssertNil(try store.resolve(next.reference))
        let receipt = try saved(store.commit(next))
        assertCounts(store, full: 4, controlled: 1)
        XCTAssertEqual(try store.resolve(next.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.readBusinessHistory().total, 2)
    }

    func testRowIDExtremeUsesFullAuditAndPreservesRequestOrdering() throws {
        let fixture = try TaskStoreExamples(), trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        let record = try RecordPersistenceExamples.snapshot(100)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(record)))
        let noChange = try RecordPersistenceExamples.edit(record, title: record.metadata.title)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.edit(noChange)))
        try fixture.sql("UPDATE requests SET rowid=9223372036854775807 WHERE commit_id IS NULL")
        let first = try create(1), receipt = try saved(store.commit(first))
        XCTAssertTrue(store.auditSnapshot.hasTaskCreationStamp)
        let candidate = try create(2), start = trace.snapshot.entries.count
        let result = Result { try store.commit(candidate) }
        let statements = trace.snapshot.entries.dropFirst(start).map(\.sql)
        XCTAssertEqual(statements.filter { $0 == "PRAGMA foreign_key_check" }.count, 2)
        XCTAssertEqual(statements.filter { $0 == "SELECT * FROM business_effects ORDER BY ordinal" }.count, 2)
        XCTAssertEqual(store.taskCreationAuditCounts.reusedBefore, 0)
        XCTAssertEqual(store.taskCreationAuditCounts.verifiedAfter, 0)
        let original = try store.resolve(first.reference)
        XCTAssertEqual(original, .alreadyCommitted(receipt))
        switch result {
        case .success(let outcome):
            XCTAssertEqual(try saved(outcome).request, candidate.reference)
            let reader = try DatabaseQueue(path: fixture.url.path)
            defer { try? reader.close() }
            let order = try reader.read { try Int64.fetchAll($0, sql: """
                SELECT r.rowid FROM business_effects b JOIN requests r
                 ON r.library=b.library AND r.invocation=b.invocation AND r.request=b.request ORDER BY b.ordinal
                """) }
            XCTAssertEqual(order.count, 3)
            XCTAssertTrue(zip(order, order.dropFirst()).allSatisfy { $0.0 < $0.1 })
            try AggregateWriteAuditOracle.audit(fixture)
        case .failure(let error):
            XCTAssertEqual(error as? TaskPersistenceError, .corruptRecord)
            XCTAssertNil(try store.resolve(candidate.reference))
            XCTAssertNil(try store.readDefinition(candidate.mutation.target.task))
            XCTAssertEqual(try store.readBusinessHistory().total, 2)
        }
    }

    func testNonEmptyRedoDefersCreationToOriginalFullAudit() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let initial = try snapshot(1)
        _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
        _ = try store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(initial, command: .complete)))
        XCTAssertFalse(store.auditSnapshot.hasTaskCreationStamp)
        let history = try store.readBusinessHistory()
        guard case .ready(let candidate) = history.undo else { return XCTFail("Expected undo") }
        let undo = try BusinessHistoryCommand(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), direction: .undo,
            candidate: candidate, newRevision: .fresh(), time: DomainExamples.instant(900))
        guard case .committed = try store.commitBusinessHistory(undo) else { return XCTFail("Expected compensation") }
        XCTAssertNotEqual(try store.readBusinessHistory().redo, .empty)
        _ = try store.commit(create(2))
        assertCounts(store, full: 4, controlled: 0)
        XCTAssertEqual(try store.readBusinessHistory().redo, .empty)
        _ = try store.commit(create(3))
        assertCounts(store, full: 4, controlled: 1)
    }

    private func saved(_ result: CommitOutcome<TaskAggregateSnapshot>) throws -> CommitReceipt<TaskAggregateSnapshot> {
        guard case .committed(let receipt) = result else { throw TaskPersistenceError.corruptRecord }
        return receipt
    }

    private func assertCounts(_ store: TemporaryTaskStore, full: Int, controlled: Int, reused: Int? = nil, line: UInt = #line) {
        let counts = store.taskCreationAuditCounts
        XCTAssertEqual(counts.full, full, line: line)
        XCTAssertEqual(counts.reusedBefore, reused ?? controlled, line: line)
        XCTAssertEqual(counts.verifiedAfter, controlled, line: line)
    }

    private func snapshot(_ id: Int, reference: ContentVersionRef? = nil) throws -> TaskAggregateSnapshot {
        let object = DomainExamples.numberedObject(id)
        let definition = try TaskDefinition(reference: .init(object: object, revision: DomainExamples.taskRevision),
            title: "新事项 e\u{301}", kind: .oneTime, allowsSkipping: true, priority: .important)
        let time = try DomainExamples.instant(500)
        let timing = try OccurrenceTiming(plan: .point(.init(instant: time, timeZone: PlanningTimeZone("Asia/Shanghai"))),
            deadline: .instant(time), reminders: [time, time])
        let occurrence = try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID,
            revision: DomainExamples.initialRevision, timing: timing)
        var blocks = [try DocumentExamples.paragraph(0, "Same task body")]
        if let reference {
            let id = DocumentExamples.block(1)
            let relation = try RelationRef(id: .fresh(), source: .init(owner: object, position: .block(id)), target: .fixed(reference))
            blocks.append(try .init(id: id, content: .reference(kind: .object, relation: relation)))
        }
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: ContractExamples.revision, blocks: blocks)
        return try .init(definition: definition, occurrence: occurrence, document: document)
    }

    private func create(_ id: Int) throws -> LocalTaskRequest { try TaskAggregateExamples.request(.create(snapshot(id))) }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ControlledRecordWriteAuditTests: XCTestCase {
    func testOrdinaryWritesMatchExposedFullAuditIncludingRawRequestsVersionsAndEffects() throws {
        let fastFixture = try TaskStoreExamples(), fullFixture = try TaskStoreExamples()
        let trace = SQLAuditTrace()
        let fast = try TemporaryTaskStore(temporaryRoot: fastFixture.root, scope: DomainExamples.scope, auditTrace: trace)
        let full = try fullFixture.open()
        defer { try? fast.close(); try? full.close() }
        _ = full.queue
        let initial = try create(11), added = try create(12)
        let metadata = try snapshot(12)
        let body = try edit(metadata, edits: [.replaceText(DocumentExamples.block(0), "New literal")])
        let withBody = try prepared(body, from: metadata)
        let title = try edit(withBody, title: "New title")
        let withTitle = try prepared(title, from: withBody)
        let equivalent = try edit(withTitle, title: "New title")
        let writes = [initial, added, body, title, equivalent]
        var fastIDs: [CommitID: CommitRequestRef] = [:], fullIDs: [CommitID: CommitRequestRef] = [:]
        for (index, write) in writes.enumerated() {
            let start = trace.snapshot.entries.count
            let lhs = try fast.commitRecord(write), rhs = try full.commitRecord(write)
            XCTAssertEqual(try RecordPersistenceExamples.output(lhs), try RecordPersistenceExamples.output(rhs))
            switch (lhs, rhs) {
            case (.committed(let left), .committed(let right)):
                XCTAssertEqual(left.request, write.reference)
                XCTAssertEqual(right.request, write.reference)
                XCTAssertNotEqual(left.commit, right.commit)
                fastIDs[left.commit] = left.request; fullIDs[right.commit] = right.request
            case (.noChange(let left), .noChange(let right)):
                XCTAssertEqual(left, right)
                XCTAssertEqual(write.reference, equivalent.reference)
            default: XCTFail("The same durable outcome must be returned")
            }
            let operations = trace.snapshot.entries.dropFirst(start).map(\.sql)
            XCTAssertEqual(operations.filter { $0 == "PRAGMA foreign_key_check" }.count, index == 0 ? 2 : 0)
            XCTAssertEqual(operations.filter { $0 == "SELECT * FROM business_effects ORDER BY ordinal" }.count, index == 0 ? 2 : 0)
        }
        assertCounts(fast, full: 2, pre: 4, post: 4)
        assertCounts(full, full: 10, pre: 0, post: 0)
        XCTAssertFalse(trace.snapshot.truncated)
        XCTAssertFalse(fast.auditSnapshot.connectionExposed)
        try independentAudit(fastFixture)
        XCTAssertEqual(try storedFacts(fastFixture, commits: fastIDs), try storedFacts(fullFixture, commits: fullIDs))
        let returned = try XCTUnwrap(fast.resolveRecord(body.reference))
        XCTAssertEqual(try fast.commitRecord(body), returned)
        assertCounts(fast, full: 4, pre: 4, post: 4)
        XCTAssertEqual(try fast.readRecord(withTitle.metadata.reference.object), withTitle)
    }

    func testPrimitiveAndRecordCannotUseEachOthersLocalProofAndBorrowClosesProof() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let first = try TaskAggregateExamples.snapshot(200)
        try store.createTask(first.definition, occurrence: first.occurrence)
        _ = try store.commitRecord(create(11))
        assertCounts(store, full: 2, pre: 0, post: 0)
        _ = try store.commitRecord(create(12))
        assertCounts(store, full: 2, pre: 1, post: 1)
        let second = try TaskAggregateExamples.snapshot(201), prior = store.auditSnapshot.fullAudits
        try store.createTask(second.definition, occurrence: second.occurrence)
        XCTAssertEqual(store.auditSnapshot.fullAudits, prior + 1)
        _ = try store.commitRecord(create(13))
        assertCounts(store, full: 4, pre: 1, post: 1)
        _ = store.queue
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        _ = try store.commitRecord(create(14))
        assertCounts(store, full: 6, pre: 1, post: 1)
        try store.close()
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertThrowsError(try store.commitRecord(create(15)))
    }

    func testExternalChangesOrNewIndexForceFullAndBadRowNeverCommits() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try store.commitRecord(create(11))
        let second = try fixture.open()
        _ = try second.commitRecord(create(12))
        try second.close()
        _ = try store.commitRecord(create(13))
        assertCounts(store, full: 4, pre: 0, post: 0)
        try fixture.sql("CREATE INDEX extra_record_clock ON records(created_at)")
        _ = try store.commitRecord(create(14))
        assertCounts(store, full: 6, pre: 0, post: 0)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        try fixture.sql("DROP INDEX extra_record_clock")
        try fixture.sql("PRAGMA application_id=33")
        _ = try store.commitRecord(create(16))
        assertCounts(store, full: 8, pre: 0, post: 0)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        try fixture.sql("UPDATE requests SET output=x'01' WHERE rowid=1")
        XCTAssertThrowsError(try store.commitRecord(create(15))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(try rootCount(fixture, object: DomainExamples.numberedObject(15)), 0)
    }

    func testObservedReadCorruptionDropsProofButMissingRecordDoesNot() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try store.commitRecord(create(11))
        let missing = DomainExamples.numberedObject(99)
        XCTAssertNil(try store.readRecord(missing))
        XCTAssertTrue(store.auditSnapshot.hasOrdinaryRecordStamp)
        try fixture.sql("UPDATE store_scope SET pipeline_head=9")
        XCTAssertThrowsError(try store.readRecord(missing)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertFalse(store.auditSnapshot.hasOrdinaryRecordStamp)
        try fixture.sql("UPDATE store_scope SET pipeline_head=0")
        _ = try store.commitRecord(create(12))
        assertCounts(store, full: 4, pre: 0, post: 0)
    }

    func testCancellationRevokesOnlyWhenItInterruptsTheFullAudit() throws {
        let fixture = try TaskStoreExamples(), trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        _ = try store.commitRecord(create(11))
        let inAudit = ContentSearchCancellation()
        trace.observe { entry in
            if entry.sql == "SELECT pipeline_head FROM store_scope" { inAudit.cancel() }
        }
        let start = trace.snapshot.entries.count
        let request = ContentSearchRequest(query: ContentSearchExamples.query())
        XCTAssertEqual(try store.search(request, cancellation: inAudit).status, .cancelled)
        let statements = trace.snapshot.entries.dropFirst(start).map { $0.sql.uppercased() }
        XCTAssertFalse(statements.contains { ["INSERT", "UPDATE", "DELETE"].contains(String($0.prefix(while: { !$0.isWhitespace }))) })
        XCTAssertFalse(store.auditSnapshot.hasOrdinaryRecordStamp)
        trace.observe(nil)
        _ = try store.commitRecord(create(12))
        assertCounts(store, full: 4, pre: 0, post: 0)

        let afterAudit = ContentSearchCancellation()
        trace.observe { entry in
            if entry.sql.hasPrefix("SELECT o.library,o.object,o.kind FROM objects o LEFT JOIN collections c") {
                afterAudit.cancel()
            }
        }
        XCTAssertEqual(try store.search(request, cancellation: afterAudit).status, .cancelled)
        XCTAssertTrue(store.auditSnapshot.hasOrdinaryRecordStamp)
        trace.observe(nil)
        _ = try store.commitRecord(create(13))
        assertCounts(store, full: 4, pre: 1, post: 1)
        XCTAssertFalse(store.auditSnapshot.connectionExposed)
    }

    func testAnExistingRequestOfAnotherKindCannotQualifyOrClaimRecord() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let task = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot(100)))
        _ = try store.commit(task)
        _ = try store.commitRecord(create(11))
        let rival = try LocalRecordRequest(reference: task.reference, mutation: .create(snapshot(12)))
        XCTAssertEqual(try store.commitRecord(rival), .rejected(.requestIdentityMismatch))
        assertCounts(store, full: 4, pre: 0, post: 0)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertNil(try store.readRecord(rival.mutation.target))
        XCTAssertEqual(try store.resolveRecord(task.reference), .rejected(.requestIdentityMismatch))
    }

    func testTriggerCannotHideAnEffectOnNoChangeAndOriginalRequestRemainsRetryable() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let initial = try snapshot(11)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(initial)))
        let noChange = try edit(initial)
        try fixture.sql("""
            CREATE TRIGGER add_unexpected_effect AFTER INSERT ON requests BEGIN
                INSERT INTO business_effects(library,kind,invocation,request,commit_id)
                VALUES (NEW.library,'recordEdit',NEW.invocation,NEW.request,'00000000-0000-4000-8000-000000000010');
                UPDATE store_scope SET business_head=business_head+1;
            END
            """)
        XCTAssertThrowsError(try store.commitRecord(noChange)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertNil(try store.resolveRecord(noChange.reference))
        XCTAssertEqual(try store.readBusinessHistory().total, 1)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        assertCounts(store, full: 3, pre: 0, post: 0)
        try fixture.sql("DROP TRIGGER add_unexpected_effect")
        guard case .noChange(let saved) = try store.commitRecord(noChange) else { return XCTFail("Expected durable no-change") }
        XCTAssertEqual(saved.request, noChange.reference)
        XCTAssertEqual(saved.output, initial)
        XCTAssertEqual(try store.readBusinessHistory().total, 1)
    }

    func testRequestRowIDExtremumAndRedoDoNotQualify() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let initial = try snapshot(11)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(initial)))
        let noop = try edit(initial)
        _ = try store.commitRecord(noop)
        // A no-change request is not ordered by a business effect, so this remains an admissible ledger.
        try fixture.sql("UPDATE requests SET rowid=9223372036854775807 WHERE commit_id IS NULL")
        _ = try store.commitRecord(edit(initial))
        let before = store.recordWriteAuditCounts
        _ = try store.commitRecord(edit(initial))
        assertCounts(store, full: before.full + 2, pre: before.reusedBefore, post: before.verifiedAfter)
        try fixture.sql("DELETE FROM requests WHERE commit_id IS NULL")
        _ = try store.commitRecord(edit(initial, title: "new title"))
        let history = try store.readBusinessHistory()
        guard case .ready(let candidate) = history.undo else { return XCTFail("Expected undo") }
        let undo = try BusinessHistoryCommand(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), direction: .undo,
            candidate: candidate, newRevision: .fresh(), newContentRevision: .fresh(), time: DomainExamples.instant(900))
        guard case .committed = try store.commitBusinessHistory(undo) else { return XCTFail("Expected compensation") }
        let redo = try store.readBusinessHistory().redo, counts = store.recordWriteAuditCounts
        let restored = try XCTUnwrap(store.readRecord(initial.metadata.reference.object))
        _ = try store.commitRecord(edit(restored))
        _ = try store.commitRecord(edit(restored))
        assertCounts(store, full: counts.full + 4, pre: counts.reusedBefore, post: counts.verifiedAfter)
        XCTAssertEqual(try store.readBusinessHistory().redo, redo)
    }

    func testRealBusyCommitInvalidatesEvidenceAndRetryUsesOriginalRequest() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.05, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? store.close(); try? reader.close() }
        _ = try store.commitRecord(create(11))
        let pending = try create(12)
        try reader.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT count(*) FROM records"), 1)
            XCTAssertEqual(try store.commitRecord(pending), .indeterminate(pending.reference))
            assertCounts(store, full: 2, pre: 1, post: 1)
            XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        }
        XCTAssertNil(try store.resolveRecord(pending.reference))
        guard case .committed(let receipt) = try store.commitRecord(pending) else { return XCTFail("Expected exactly one durable request") }
        assertCounts(store, full: 4, pre: 1, post: 1)
        // Lose the delivered value and recover exclusively by its original identity.
        XCTAssertEqual(try store.resolveRecord(pending.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.readBusinessHistory().total, 2)
        try independentAudit(fixture)
    }

    private func assertCounts(_ store: TemporaryTaskStore, full: Int, pre: Int, post: Int, line: UInt = #line) {
        let actual = store.recordWriteAuditCounts
        XCTAssertEqual(actual.full, full, line: line)
        XCTAssertEqual(actual.reusedBefore, pre, line: line)
        XCTAssertEqual(actual.verifiedAfter, post, line: line)
    }

    private func rootCount(_ fixture: TaskStoreExamples, object: ObjectRef) throws -> Int {
        let db = try DatabaseQueue(path: fixture.url.path)
        defer { try? db.close() }
        return try db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM objects WHERE object=?",
            arguments: [object.object.rawValue.uuidString]) ?? -1 }
    }

    private func independentAudit(_ fixture: TaskStoreExamples) throws {
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? reader.close() }
        try reader.read { try TaskStoreSchema.validateAdmission($0, scope: DomainExamples.scope) }
    }

    private func storedFacts(_ fixture: TaskStoreExamples, commits: [CommitID: CommitRequestRef]) throws -> [String: [[DatabaseValue]]] {
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? reader.close() }
        let names = ["objects", "records", "documents", "issued_content_revisions", "requests", "business_effects", "store_scope"]
        return try reader.read { db in
            try Dictionary(uniqueKeysWithValues: names.map { name in
                let rows = try Row.fetchAll(db, sql: "SELECT rowid AS sequence,* FROM " + name + " ORDER BY rowid")
                let values = try rows.map { row in
                    try row.columnNames.map { column -> DatabaseValue in
                        guard column == "commit_id", let value: String = row[column] else { return row[column] }
                        let uuid = try XCTUnwrap(UUID(uuidString: value))
                        let reference = try XCTUnwrap(commits[.init(rawValue: uuid)])
                        return reference.request.rawValue.uuidString.databaseValue
                    }
                }
                return (name, values)
            })
        }
    }

    private func snapshot(_ object: Int) throws -> RecordAggregateSnapshot {
        let canonical = DomainExamples.numberedObject(object)
        let metadata = try RecordPersistenceExamples.metadata(canonical, revision: DomainExamples.taskRevision)
        return try .init(metadata: metadata, document: ContentDocument(owner: .init(object: canonical, kind: .record),
            revision: ContractExamples.revision, blocks: [DocumentExamples.paragraph(0, "Original")]))
    }

    private func create(_ object: Int) throws -> LocalRecordRequest {
        try RecordPersistenceExamples.operation(.create(snapshot(object)))
    }

    private func edit(_ value: RecordAggregateSnapshot, title: String? = nil, edits: [DocumentEdit] = []) throws -> LocalRecordRequest {
        try RecordPersistenceExamples.operation(.edit(RecordPersistenceExamples.edit(value,
            title: title ?? value.metadata.title, edits: edits)))
    }

    private func prepared(_ request: LocalRecordRequest, from state: RecordAggregateSnapshot) throws -> RecordAggregateSnapshot {
        try RecordAggregatePreparation.apply(request.mutation, current: state).snapshot
    }
}

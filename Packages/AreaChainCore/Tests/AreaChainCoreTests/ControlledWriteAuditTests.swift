import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import SQLite3
import XCTest

final class ControlledWriteAuditTests: XCTestCase {
    func testClosedConnectionWritesHaveConstantFullAuditWorkAcrossGrowingCorpus() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        for index in 0..<20 {
            let object = DomainExamples.numberedObject(9_000 + index)
            try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object))
            try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(.init(object: object, kind: .taskDescription)))
        }
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
        XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 40)
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        XCTAssertNotNil(try store.readDocument(.init(object: DomainExamples.numberedObject(9_019), kind: .taskDescription)))
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
    }

    func testEveryControlledMutationAndNoChangeKeepsOneFullAuditAndExactValues() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let document = try DocumentPersistenceExamples.rich(.init(object: original.reference.task, kind: .taskDescription))
        try store.fixtureCreateDocument(document)
        let replacement = try TaskDefinition(reference: .init(object: original.reference.task, revision: DomainExamples.changedRevision),
                                             title: "新模板", kind: .oneTime, allowsSkipping: true)
        try store.updateDefinition(replacement, expectedRevision: DomainExamples.taskRevision)
        let completed = try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(200)).occurrence
        XCTAssertEqual(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(from: completed.revision, to: DomainExamples.nextRevision), fact: DomainExamples.fact(900)), .noChange(completed))
        let context = DocumentExamples.context(owner: document.owner)
        let changed = try store.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "新正文e\u{301}\n")], context: context).document
        let unchanged = try store.fixtureApplyDocument([], context: .init(owner: document.owner,
            expectedRevision: changed.revision, newRevision: ContractExamples.revision))
        XCTAssertEqual(unchanged, .noChange(changed))
        XCTAssertEqual(try store.readDefinition(original.reference.task), replacement)
        XCTAssertEqual(try store.readOccurrence(original.reference), completed)
        XCTAssertEqual(try store.readDocument(document.owner), changed)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
        XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 7)
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
    }

    func testExternalNonTargetDocumentCorruptionInvalidatesRecordAndRejectsWrite() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
        try fixture.sql("UPDATE documents SET payload=x'0001'")
        let object = DomainExamples.numberedObject(9_100)
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertNil(try store.readDefinition(object))
    }

    func testNativeBlobWriteAfterBorrowCannotUseUnchangedTotalChangesAsProof() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        // 资格专测仍走旧受控正文写；记录聚合则另测完整前后审计。
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.task))
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        try store.queue.writeWithoutTransaction { db in
            let rowid = try Int64.fetchOne(db, sql: "SELECT rowid FROM documents")!
            let before = try Int64.fetchOne(db, sql: "SELECT total_changes()")!
            var blob: OpaquePointer?
            XCTAssertEqual(sqlite3_blob_open(db.sqliteConnection, "main", "documents", "payload", rowid, 1, &blob), SQLITE_OK)
            let opened = try XCTUnwrap(blob)
            defer { sqlite3_blob_close(opened) }
            var invalid: UInt8 = 0
            XCTAssertEqual(sqlite3_blob_write(opened, &invalid, 1, 0), SQLITE_OK)
            XCTAssertEqual(try Int64.fetchOne(db, sql: "SELECT total_changes()"), before)
        }
        XCTAssertTrue(store.auditSnapshot.connectionExposed)
        let object = DomainExamples.numberedObject(9_101)
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 2)
    }

    func testTriggerMutatingNonTargetDocumentUsesFullPostAndRollsBackEverything() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try store.fixtureCreateDocument(document)
        try fixture.sql("CREATE TRIGGER damage AFTER INSERT ON tasks BEGIN UPDATE documents SET payload=x'0001'; END")
        let object = DomainExamples.numberedObject(9_102)
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertEqual(try store.readDocument(document.owner), document)
        XCTAssertNil(try store.readDefinition(object))
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
    }

    func testFailedDuplicateDropsRecordAndNextSuccessMustAuditAgain() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .duplicateIdentity) }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.task))
        XCTAssertEqual(store.auditSnapshot.fullAudits, 1)
        try store.close()
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertTrue(reopened.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(reopened.auditSnapshot.admissionFullAudits, 1)
        XCTAssertEqual(reopened.auditSnapshot.initialFullAudits, 1)
    }

    func testReadsRejectTemporaryShadowAndAttachedDatabaseWithoutCleaningThem() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        try store.queue.write { try $0.execute(sql: "CREATE TEMP VIEW tasks AS SELECT * FROM main.tasks") }
        XCTAssertThrowsError(try store.readDefinition(ContractExamples.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertThrowsError(try store.readOccurrence(DomainExamples.occurrence().reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore)
        }
        XCTAssertThrowsError(try store.readDocument(DocumentExamples.record)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        try store.queue.write { try $0.execute(sql: "DROP VIEW temp.tasks; ATTACH ':memory:' AS untrusted") }
        XCTAssertThrowsError(try store.readDefinition(ContractExamples.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try store.queue.read { try Row.fetchAll($0, sql: "PRAGMA database_list").count }, 3)
        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertNotNil(try reopened.readDefinition(ContractExamples.task))
    }
}

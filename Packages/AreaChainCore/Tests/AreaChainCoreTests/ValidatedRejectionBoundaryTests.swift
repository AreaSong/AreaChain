import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ValidatedRejectionBoundaryTests: XCTestCase {
    private func normalized(_ sql: String) -> String { sql.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private func isCommit(_ sql: String) -> Bool { ["commit", "commit transaction"].contains(normalized(sql)) }

    func testMissingAndStaleGuardsFromAllThreeEntrypointsKeepOriginalRefusalsAndState() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let document = try DocumentPersistenceExamples.rich(.init(object: original.reference.task, kind: .taskDescription))
        try store.fixtureCreateDocument(document)
        let replacement = try TaskDefinition(reference: .init(object: original.reference.task, revision: DomainExamples.changedRevision),
                                             title: "新版", kind: .oneTime)
        let missing = try DomainExamples.definition(object: DomainExamples.childTask)
        XCTAssertThrowsError(try store.updateDefinition(replacement, expectedRevision: DomainExamples.nextRevision)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        XCTAssertThrowsError(try store.updateDefinition(missing, expectedRevision: DomainExamples.initialRevision)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .missingObject)
        }
        XCTAssertThrowsError(try store.applyOccurrence(DomainExamples.occurrence(object: DomainExamples.childTask).reference,
            command: .complete, context: DomainExamples.edit(), fact: DomainExamples.fact(100))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .missingObject)
        }
        XCTAssertThrowsError(try store.fixtureApplyDocument([], context: .init(owner: document.owner,
            expectedRevision: ContractExamples.nextRevision, newRevision: ContractExamples.revision))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        let absent = DocumentOwner(object: DomainExamples.childTask, kind: .record)
        XCTAssertThrowsError(try store.fixtureApplyDocument([], context: DocumentExamples.context(owner: absent))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .missingObject)
        }
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
        XCTAssertEqual(try store.readDocument(document.owner), document)
    }

    func testExternalCommitAfterConstructorOrRefusalRequiresNewAuditAndCannotSealBadPayload() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let original = try fixture.seed(first)
        try first.close()
        let trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        let other = try fixture.open()
        defer { try? other.close() }
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try other.fixtureCreateDocument(document)
        for _ in 0..<2 {
            XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
                XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
            }
        }
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 1)
        XCTAssertEqual(trace.snapshot.entries.filter { $0.role == .writer && normalized($0.sql).contains("from documents d left join tasks t") }.count, 2)
        try fixture.sql("UPDATE documents SET payload=x'0001'")
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testBorrowedHandleForcesSemanticRejectionToRollbackAndNeverReseal() throws {
        let fixture = try TaskStoreExamples()
        let trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        let original = try fixture.seed(store)
        _ = store.queue
        let count = trace.snapshot.entries.count
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        let sql = trace.snapshot.entries.dropFirst(count).map(\.sql)
        XCTAssertEqual(sql.filter { isCommit($0) }.count, 0)
        XCTAssertEqual(sql.filter { normalized($0).hasPrefix("rollback") }.count, 1)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertTrue(store.auditSnapshot.connectionExposed)
    }

    func testTriggerSQLAfterGuardStaleStillRollsBackAndRestoresNonTargetDocument() throws {
        let fixture = try TaskStoreExamples()
        let trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try store.fixtureCreateDocument(document)
        try fixture.sql("""
            CREATE TRIGGER ignore_update BEFORE UPDATE ON occurrences BEGIN
                UPDATE documents SET payload=x'0001'; SELECT RAISE(IGNORE); END
            """)
        let count = trace.snapshot.entries.count
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(100))) { XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision) }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        let sql = trace.snapshot.entries.dropFirst(count).map(\.sql)
        XCTAssertEqual(try store.readDocument(document.owner), document)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
        XCTAssertTrue(sql.contains { normalized($0).hasPrefix("update occurrences set") })
        XCTAssertEqual(sql.filter { isCommit($0) }.count, 0)
        XCTAssertEqual(sql.filter { normalized($0).hasPrefix("rollback") }.count, 1)
    }

    func testUnknownObjectsOrConfigurationNeverAuthorizeEmptyCommit() throws {
        for mutation in ["CREATE VIEW extra AS SELECT 1", "PRAGMA user_version=99", "PRAGMA application_id=33"] {
            let fixture = try TaskStoreExamples()
            let trace = SQLAuditTrace()
            let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
            defer { try? store.close() }
            let original = try fixture.seed(store)
            try fixture.sql(mutation)
            let count = trace.snapshot.entries.count
            XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
                XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
            }
            let sql = trace.snapshot.entries.dropFirst(count).map(\.sql)
            XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
            XCTAssertEqual(sql.filter { isCommit($0) }.count, 0)
            XCTAssertEqual(sql.filter { normalized($0).hasPrefix("rollback") }.count, 1)
        }
    }

    func testPureDomainErrorWithoutPrivateMarkerStillDropsRecord() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(to: original.revision), fact: DomainExamples.fact(100))) {
            XCTAssertEqual($0 as? DomainValidation, .unchangedRevision)
        }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }
}

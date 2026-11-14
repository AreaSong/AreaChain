import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class WriteAuditFallbackTests: XCTestCase {
    func testTemporaryTriggerChangingUnrelatedPayloadStillRollsBackWholeWrite() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try store.fixtureCreateDocument(document)
        try store.queue.write { try $0.execute(sql: "CREATE TEMP TRIGGER damage AFTER INSERT ON main.tasks BEGIN UPDATE documents SET payload=x'0001'; END") }
        let object = DomainExamples.numberedObject(9_200)
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertEqual(try store.readDocument(document.owner), document)
        XCTAssertNil(try store.readDefinition(object))
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM temp.sqlite_schema WHERE type='trigger'") }, 1)
    }

    func testChangedPersistentConfigurationAndUnknownSchemaNeverGetControlledQualification() throws {
        for sql in ["PRAGMA user_version=99", "PRAGMA application_id=33", "CREATE VIEW unknown_object AS SELECT 1"] {
            let fixture = try TaskStoreExamples()
            let store = try fixture.open()
            defer { try? store.close() }
            _ = try fixture.seed(store)
            try fixture.sql(sql)
            try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.task))
            XCTAssertEqual(store.auditSnapshot.fullAudits, 2)
            XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 1)
            XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        }
    }

    func testUnknownViewPresentAtOpenDoesNotBecomeTrustedByBaselineCapture() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        _ = try fixture.seed(first)
        try first.close()
        try fixture.sql("CREATE VIEW unknown_object AS SELECT 1")
        let store = try fixture.open()
        defer { try? store.close() }
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
        XCTAssertEqual(store.auditSnapshot.fullAudits, 2)
        XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 0)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
    }

    func testEveryBorrowedConfigurationUsesFullValidationAndCannotReseal() throws {
        for setting in ["foreign_keys=OFF", "ignore_check_constraints=ON", "defer_foreign_keys=ON", "recursive_triggers=ON"] {
            let fixture = try TaskStoreExamples()
            let store = try fixture.open()
            defer { try? store.close() }
            _ = try fixture.seed(store)
            try store.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA \(setting)") }
            try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
            XCTAssertEqual(store.auditSnapshot.fullAudits, 2)
            XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
            XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 1)
        }
    }

    private final class ReaderResult: @unchecked Sendable {
        let lock = NSLock()
        var error: Error?
        func failed(_ error: Error) { lock.lock(); defer { lock.unlock() }; self.error = error }
    }

    func testRealCommitBusyDropsRecordAndRollsBackCandidateBeforeRetry() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.05, journal: .rollbackDelete)
        defer { try? store.close() }
        _ = try fixture.seed(store)
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? reader.close() }
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let result = ReaderResult()
        DispatchQueue.global().async {
            defer { done.signal() }
            do { try reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks")
                entered.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { result.failed(error) }
        }
        defer { release.signal() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.task)
        XCTAssertThrowsError(try store.fixtureCreateDocument(document)) { XCTAssertEqual($0 as? TaskPersistenceError, .busy) }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        release.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertNil(result.error)
        XCTAssertNil(try store.readDocument(document.owner))
        try store.fixtureCreateDocument(document)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 1)
        XCTAssertEqual(try store.readDocument(document.owner), document)
    }
}

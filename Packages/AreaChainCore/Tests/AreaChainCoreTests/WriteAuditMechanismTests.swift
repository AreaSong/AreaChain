import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class WriteAuditMechanismTests: XCTestCase {
    func testBorrowAfterCommittedRecordPermanentlyInvalidatesIt() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        _ = store.queue
        XCTAssertTrue(store.auditSnapshot.connectionExposed)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 2)
    }

    func testRealConnectionOwnCommitAndRollbackCannotUseDataVersionAlone() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let connection = store.queue
        let initial = try connection.read { try WriteAuditStamp.capture($0) }
        _ = try fixture.seed(store)
        let ownCommit = try connection.read { try WriteAuditStamp.capture($0) }
        XCTAssertEqual(ownCommit.externalVersion, initial.externalVersion)
        XCTAssertEqual(ownCommit.localChanges - initial.localChanges, 7)
        try connection.writeWithoutTransaction { db in
            try db.inTransaction(.immediate) {
                try db.execute(sql: "UPDATE tasks SET revision = revision")
                return .rollback
            }
        }
        let rollback = try connection.read { try WriteAuditStamp.capture($0) }
        XCTAssertEqual(rollback.localChanges, ownCommit.localChanges + 1)
        XCTAssertEqual(rollback.externalVersion, ownCommit.externalVersion)
        XCTAssertNotNil(try store.readDefinition(ContractExamples.task))
    }

    func testForeignCommitChangesVersionOnlyAfterHeldReadEnds() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        let foreign = try DatabaseQueue(path: fixture.url.path)
        defer { try? foreign.close() }
        let connection = store.queue
        let old = try connection.read { db in
            _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks")
            let before = try WriteAuditStamp.capture(db)
            try foreign.write { try $0.execute(sql: "UPDATE tasks SET revision = '00000000-0000-4000-8000-000000000999'") }
            XCTAssertEqual(try WriteAuditStamp.capture(db).externalVersion, before.externalVersion)
            return before
        }
        let next = try connection.read { db in
            _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks")
            return try WriteAuditStamp.capture(db)
        }
        XCTAssertNotEqual(next.externalVersion, old.externalVersion)
        XCTAssertEqual(next.localChanges, old.localChanges)
    }

    func testCommitThenExternalChangeCannotBeSealedWithANewVersionForOldAudit() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        _ = try fixture.seed(store)
        let queue = store.queue
        let state = WriteAuditState()
        var transactionStamp: WriteAuditStamp?
        try queue.writeWithoutTransaction { db in
            try db.inTransaction(.immediate) {
                try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope)
                transactionStamp = try WriteAuditStamp.capture(db)
                return .commit
            }
        }
        let audited = try XCTUnwrap(transactionStamp)
        state.configure(audited)
        try fixture.sql("UPDATE tasks SET revision='00000000-0000-4000-8000-000000000999'")
        state.committed(audited)
        try queue.writeWithoutTransaction { db in
            try db.inTransaction(.immediate) {
                let next = try WriteAuditStamp.capture(db)
                XCTAssertNotEqual(next.externalVersion, audited.externalVersion)
                XCTAssertFalse(state.matches(next))
                return .rollback
            }
        }
    }

    func testUnknownTemporaryShadowIsRejectedWithoutRemoval() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        try store.queue.write { try $0.execute(sql: "CREATE TEMP VIEW tasks AS SELECT 1 AS wrong") }
        XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM temp.sqlite_schema WHERE name='tasks'") }, 1)
    }
}

import ApplicationCore
import Domain
@testable import LocalData
import XCTest

final class TemporaryConnectionSettingsTests: XCTestCase {
    func testOwnedSettingsAreActualValuesWithoutBorrowingOrSealingAuditRecord() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let before = store.auditSnapshot
        let settings = try store.readConnectionSettings()
        XCTAssertEqual(settings.busyMilliseconds, 200)
        XCTAssertEqual(settings.journal, "wal")
        XCTAssertEqual(settings.synchronous, 2)
        XCTAssertTrue(settings.foreignKeys)
        XCTAssertEqual(store.auditSnapshot, before)
        _ = try fixture.seed(store)
        let sealed = store.auditSnapshot
        XCTAssertTrue(sealed.hasCommittedRecord)
        XCTAssertFalse(sealed.connectionExposed)
        XCTAssertEqual(try store.readConnectionSettings(), settings)
        XCTAssertEqual(store.auditSnapshot, sealed)
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.task))
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
        XCTAssertEqual(store.auditSnapshot.controlledPostChecks, 2)
    }

    func testExplicitDeleteSettingsAndClosedConnectionFailureCannotReturnStaleSnapshot() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 3, journal: .rollbackDelete)
        let settings = try store.readConnectionSettings()
        XCTAssertEqual(settings.busyMilliseconds, 3_000)
        XCTAssertEqual(settings.journal, "delete")
        XCTAssertEqual(settings.synchronous, 2)
        XCTAssertTrue(settings.foreignKeys)
        try store.close()
        XCTAssertThrowsError(try store.readConnectionSettings()) { XCTAssertEqual($0 as? TaskPersistenceError, .unavailable) }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertFalse(store.auditSnapshot.connectionExposed)
    }
}

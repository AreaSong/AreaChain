import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ValidatedRejectionAuditTests: XCTestCase {
    func testInitializationAlreadyHoldsAnAuditFromItsOwnCommittedTransaction() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
        _ = try fixture.seed(store)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
    }

    func testRepeatedPreDMLStaleRefusalsKeepVerifiedStateAndOriginalError() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let before = store.auditSnapshot.fullAudits
        for _ in 0..<3 {
            XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
                XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
            }
            XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        }
        XCTAssertEqual(store.auditSnapshot.fullAudits, before)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }

    func testNonTargetBadPayloadIsNotWashedByStaleRefusal() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
        try fixture.sql("UPDATE documents SET payload=x'0001'")
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }
}

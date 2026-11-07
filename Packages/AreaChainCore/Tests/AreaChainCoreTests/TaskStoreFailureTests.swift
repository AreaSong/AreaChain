import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class TaskStoreFailureTests: XCTestCase {
    func testNonFiniteEncodedFactTimeIsRejectedAsCorruption() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        _ = try store.applyOccurrence(original.reference, command: .complete, context: DomainExamples.edit(), fact: DomainExamples.fact(100))
        let raw = try DatabaseQueue(path: fixture.url.path)
        defer { try? raw.close() }
        try raw.write { db in
            let data = try XCTUnwrap(Data.fetchOne(db, sql: "SELECT payload FROM occurrences"))
            let source = try XCTUnwrap(String(data: data, encoding: .utf8))
            let replaced = source.replacingOccurrences(of: #""recordedAt":-?[0-9]+(?:\.[0-9]+)?"#,
                with: #""recordedAt":1e400"#, options: .regularExpression)
            XCTAssertNotEqual(replaced, source)
            try db.execute(sql: "UPDATE occurrences SET payload = ?", arguments: [Data(replaced.utf8)])
        }
        XCTAssertThrowsError(try store.readOccurrence(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testSemanticallyCorruptSnapshotIsRejectedInsteadOfRepairingFacts() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let raw = try DatabaseQueue(path: fixture.url.path)
        defer { try? raw.close() }
        try raw.write { db in
            let data = try XCTUnwrap(Data.fetchOne(db, sql: "SELECT payload FROM occurrences"))
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["state"] = "completed"
            let changed = try JSONSerialization.data(withJSONObject: json)
            try db.execute(sql: "UPDATE occurrences SET payload = ?", arguments: [changed])
        }
        XCTAssertThrowsError(try store.readOccurrence(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testAbortedSecondInsertRollsBackFirstObjectWithoutSuccess() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        try fixture.sql("CREATE TRIGGER fail_creation BEFORE INSERT ON occurrences BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END")
        XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence) }
        let reference = try DomainExamples.occurrence(allowsSkipping: true).reference
        XCTAssertNil(try store.readDefinition(ContractExamples.task))
        XCTAssertNil(try store.readOccurrence(reference))
        try fixture.sql("DROP TRIGGER fail_creation")
        let created = try fixture.seed(store)
        XCTAssertEqual(try store.readOccurrence(created.reference), created)
    }

    func testAbortedUpdateKeepsRevisionAndFactsAndRetryCanSucceed() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        try fixture.sql("CREATE TRIGGER fail_update AFTER UPDATE ON occurrences BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END")
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence)
        }
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
        try fixture.sql("DROP TRIGGER fail_update")
        let updated = try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500)).occurrence
        XCTAssertEqual(updated.state, .completed)
        XCTAssertEqual(updated.facts.count, 1)
        XCTAssertEqual(try store.readOccurrence(original.reference), updated)
    }

    func testDuplicateCrossLibraryAndMismatchedReferencesAreRejected() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .duplicateIdentity) }
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.task.object)
        XCTAssertThrowsError(try store.readDefinition(foreign)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(),
            occurrence: DomainExamples.occurrence(object: DomainExamples.childTask))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence)
        }
        XCTAssertThrowsError(try fixture.sql("INSERT INTO occurrences SELECT * FROM occurrences"))
        XCTAssertThrowsError(try fixture.sql("""
            INSERT INTO occurrences(library, task, occurrence, revision, payload)
            SELECT library, 'missing-task', occurrence, revision, payload FROM occurrences
            """))
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }

    func testStaleInvalidAndMissingMutationsCannotChangeStoredValue() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(1))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(to: original.revision), fact: DomainExamples.fact(1))) {
            XCTAssertEqual($0 as? DomainValidation, .unchangedRevision)
        }
        let missing = try DomainExamples.occurrence(object: DomainExamples.childTask).reference
        XCTAssertNil(try store.readOccurrence(missing))
        XCTAssertThrowsError(try store.applyOccurrence(missing, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(1))) { XCTAssertEqual($0 as? TaskPersistenceError, .missingObject) }
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }

    func testCorruptRecordDoesNotBecomeEmptyObjectAndClosedConnectionCannotSave() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let original = try fixture.seed(store)
        try fixture.sql("UPDATE occurrences SET payload = x'0001'")
        XCTAssertThrowsError(try store.readOccurrence(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        try store.close()
        XCTAssertThrowsError(try store.readDefinition(ContractExamples.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .unavailable) }
    }
}

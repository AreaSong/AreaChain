import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskStoreIntegrityTests: XCTestCase {
    private struct Evidence: Equatable {
        let tasks: Int
        let occurrences: Int
        let scopeRows: Int
        let violations: Int
        let revision: String?
        let payload: Data?
    }

    private func externalDamage(_ fixture: TaskStoreExamples, sql: String) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = false
        let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? external.close() }
        try external.write { try $0.execute(sql: sql) }
    }

    private func evidence(_ fixture: TaskStoreExamples) throws -> Evidence {
        let external = try DatabaseQueue(path: fixture.url.path)
        defer { try? external.close() }
        return try external.read { db in
            Evidence(tasks: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks") ?? -1,
                occurrences: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM occurrences") ?? -1,
                scopeRows: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM store_scope") ?? -1,
                violations: try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").count,
                revision: try String.fetchOne(db, sql: "SELECT revision FROM occurrences"),
                payload: try Data.fetchOne(db, sql: "SELECT payload FROM occurrences"))
        }
    }

    func testOpeningExistingOrphanRejectsAndPreservesEntireSyntheticFile() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        _ = try fixture.seed(store)
        try store.close()
        try externalDamage(fixture, sql: "DELETE FROM tasks")
        let before = try evidence(fixture)
        XCTAssertEqual(before.tasks, 0)
        XCTAssertEqual(before.occurrences, 1)
        XCTAssertEqual(before.violations, 1)
        let bytes = try Data(contentsOf: fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try evidence(fixture), before)
        XCTAssertEqual(try Data(contentsOf: fixture.url), bytes)
    }

    func testExternalOrphanAfterOpeningCannotBeReadUpdatedOrImplicitlyRepaired() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        try externalDamage(fixture, sql: "DELETE FROM tasks")
        let before = try evidence(fixture)
        XCTAssertEqual(before.violations, 1)
        XCTAssertThrowsError(try store.readOccurrence(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.readDefinition(original.reference.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        let fact = try DomainExamples.fact(500)
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: fact)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try evidence(fixture), before)
        XCTAssertEqual(original.state, .pending)
        XCTAssertEqual(original.facts, [])
        XCTAssertEqual(fact.recordedAt, try DomainExamples.instant(500))
    }

    func testExternalScopeDeletionRejectsReadsAndEveryWriteWithoutReplacingRows() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        try externalDamage(fixture, sql: "DELETE FROM store_scope")
        let before = try evidence(fixture)
        XCTAssertEqual(before.scopeRows, 0)
        XCTAssertGreaterThan(before.violations, 0)
        XCTAssertThrowsError(try store.readOccurrence(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.readDefinition(original.reference.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        let replacement = try TaskDefinition(reference: .init(object: original.reference.task, revision: DomainExamples.changedRevision),
                                             title: "候选新标题", kind: .oneTime)
        XCTAssertThrowsError(try store.updateDefinition(replacement, expectedRevision: DomainExamples.taskRevision)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try evidence(fixture), before)
    }

    func testOccurrenceCannotBypassCorruptedParentPayloadWithValidForeignKeys() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        try externalDamage(fixture, sql: "UPDATE tasks SET payload = x'0001'")
        let before = try evidence(fixture)
        XCTAssertEqual(before.violations, 0)
        XCTAssertThrowsError(try store.readOccurrence(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try evidence(fixture), before)
    }

    func testTransactionPostcheckRollsBackOrphanCreatedByFaultedConnectionAndTrigger() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try fixture.seed(store)
        try fixture.sql("CREATE TRIGGER remove_parent AFTER UPDATE ON occurrences BEGIN DELETE FROM tasks; END")
        let before = try evidence(fixture)
        // 合成故障把写连接的外键开关关闭，独立验证提交前核对而非仅依赖 SQLite 的即时约束。
        try store.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA foreign_keys = OFF") }
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try evidence(fixture), before)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
        try store.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA foreign_keys = ON") }
    }
}

import ApplicationCore
import CoreData
import CoreContracts
@testable import CoreDataCandidate
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class DocumentIntegrityTests: XCTestCase {
    private let alphabeticObject = ObjectRef(library: ContractExamples.library,
        object: .init(rawValue: ContractExamples.uuid("AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")))

    func testCanonicalRootUUIDRejectsTwoStringKeysForSameLogicalObject() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open(); defer { try? store.close() }
        let task = try DomainExamples.occurrence(object: alphabeticObject)
        try store.createTask(DomainExamples.definition(object: alphabeticObject), occurrence: task)
        var configuration = Configuration(); configuration.foreignKeysEnabled = false
        let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? external.close() }
        try external.write { db in
            try db.execute(sql: """
                INSERT INTO objects SELECT library, lower(object), kind FROM objects;
                INSERT INTO tasks(library, object, revision, payload, recycled, kind)
                SELECT library, lower(object), revision, payload, recycled, kind FROM tasks;
                INSERT INTO occurrences SELECT library, lower(task), occurrence, revision, payload FROM occurrences;
                """)
        }
        XCTAssertEqual(try external.read { try Row.fetchAll($0, sql: "PRAGMA foreign_key_check").count }, 0)
        XCTAssertEqual(try external.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects") }, 2)
        XCTAssertThrowsError(try store.readDefinition(alphabeticObject)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.applyOccurrence(task.reference, command: .complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(500))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try external.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects") }, 2)
    }

    func testNoncanonicalDocumentIndexCannotPretendValidTaskHasNoDescription() throws {
        let owner = DocumentOwner(object: alphabeticObject, kind: .taskDescription)
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let document = try DocumentPersistenceExamples.rich(owner)
            switch engine {
            case .grdb:
                let store = try fixture.open(); defer { try? store.close() }
                try store.createTask(DomainExamples.definition(object: alphabeticObject), occurrence: DomainExamples.occurrence(object: alphabeticObject))
                try store.fixtureCreateDocument(document)
                var configuration = Configuration(); configuration.foreignKeysEnabled = false
                let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
                defer { try? external.close() }
                try external.write { try $0.execute(sql: "PRAGMA ignore_check_constraints=ON; UPDATE documents SET object=lower(object)") }
                XCTAssertThrowsError(try store.readDocument(owner)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertThrowsError(try store.fixtureApplyDocument([], context: DocumentExamples.context(owner: owner))) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
                }
                XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertEqual(try external.read { try String.fetchOne($0, sql: "SELECT object FROM objects") }, alphabeticObject.object.rawValue.uuidString)
            case .coreData:
                let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
                defer { try? store.close() }
                try store.createTask(DomainExamples.definition(object: alphabeticObject), occurrence: DomainExamples.occurrence(object: alphabeticObject))
                try store.fixtureCreateDocument(document)
                let external = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
                external.persistentStoreCoordinator = store.coordinator
                let lowered = alphabeticObject.object.rawValue.uuidString.lowercased()
                try external.performAndWait {
                    for row in try store.rows("Document", context: external) {
                        row.setValue(lowered, forKey: "object")
                    }
                    try external.save()
                }
                XCTAssertThrowsError(try store.readDocument(owner)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertThrowsError(try store.fixtureApplyDocument([], context: DocumentExamples.context(owner: owner))) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
                }
                XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
                }
            }
        }
    }

    func testActiveRecordPayloadWithoutRegisteredRootIsCorruptionNotReadableBody() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try store.fixtureCreateDocument(original)
        var configuration = Configuration(); configuration.foreignKeysEnabled = false
        let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? external.close() }
        let before = try external.read { try Data.fetchOne($0, sql: "SELECT payload FROM documents") }
        try external.write { try $0.execute(sql: "DELETE FROM objects") }
        XCTAssertThrowsError(try store.readDocument(original.owner)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.fixtureApplyDocument([.remove(DocumentExamples.block(0))], context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertEqual(try external.read { try Data.fetchOne($0, sql: "SELECT payload FROM documents") }, before)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testRegisteredTaskWithoutTaskEntityDoesNotBecomeAbsentInEitherEngine() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            switch engine {
            case .grdb:
                let store = try fixture.open()
                defer { try? store.close() }
                let task = try fixture.seed(store)
                XCTAssertNil(try store.readDocument(.init(object: task.reference.task, kind: .taskDescription)))
                var configuration = Configuration(); configuration.foreignKeysEnabled = false
                let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
                defer { try? external.close() }
                try external.write { try $0.execute(sql: "DELETE FROM occurrences; DELETE FROM tasks") }
                XCTAssertThrowsError(try store.readDefinition(task.reference.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertThrowsError(try store.readOccurrence(task.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertEqual(try external.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects") }, 1)
            case .coreData:
                let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
                defer { try? store.close() }
                let task = try DomainExamples.occurrence()
                try store.createTask(DomainExamples.definition(), occurrence: task)
                XCTAssertNil(try store.readDocument(.init(object: task.reference.task, kind: .taskDescription)))
                let external = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
                external.persistentStoreCoordinator = store.coordinator
                try external.performAndWait {
                    for row in try store.rows("Occurrence", context: external) { external.delete(row) }
                    external.processPendingChanges()
                    for row in try store.rows("Task", context: external) { external.delete(row) }
                    try external.save()
                }
                XCTAssertThrowsError(try store.readDefinition(task.reference.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertThrowsError(try store.readOccurrence(task.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
                }
            }
        }
    }
}

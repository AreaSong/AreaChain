import ApplicationCore
import CoreContracts
import CoreData
@testable import CoreDataCandidate
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class DocumentFailureTests: XCTestCase {
    func testRecordCreationFailureRollsBackRootAndBodyOnBothEngines() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
            switch engine {
            case .grdb:
                let store = try fixture.open(); defer { try? store.close() }
                try fixture.sql("CREATE TRIGGER fail_document BEFORE INSERT ON documents BEGIN SELECT RAISE(ABORT,'synthetic'); END")
                XCTAssertThrowsError(try store.fixtureCreateDocument(document)) { XCTAssertEqual($0 as? DocumentPersistenceError, .invalidDocument) }
                try store.queue.read {
                    XCTAssertEqual(try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects"), 0)
                    XCTAssertEqual(try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM documents"), 0)
                }
                try fixture.sql("DROP TRIGGER fail_document")
                try store.fixtureCreateDocument(document)
                XCTAssertEqual(try store.readDocument(document.owner), document)
            case .coreData:
                let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
                defer { try? store.close() }
                store.omitNextDocumentPayload = true
                XCTAssertThrowsError(try store.fixtureCreateDocument(document)) { XCTAssertEqual($0 as? DocumentPersistenceError, .invalidDocument) }
                try store.operation {
                    XCTAssertEqual(try store.rows("ObjectRoot", context: $0).count, 0)
                    XCTAssertEqual(try store.rows("Document", context: $0).count, 0)
                }
                try store.fixtureCreateDocument(document)
                XCTAssertEqual(try store.readDocument(document.owner), document)
            }
        }
    }

    func testTaskCreationFailureLeavesObjectIDAvailableForRecordBody() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let owner = DocumentOwner(object: ContractExamples.task, kind: .record)
            let document = try DocumentPersistenceExamples.rich(owner)
            switch engine {
            case .grdb:
                let store = try fixture.open(); defer { try? store.close() }
                try fixture.sql("CREATE TRIGGER fail_occurrence BEFORE INSERT ON occurrences BEGIN SELECT RAISE(ABORT,'synthetic'); END")
                XCTAssertThrowsError(try fixture.seed(store)) { XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence) }
                XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects") }, 0)
                try fixture.sql("DROP TRIGGER fail_occurrence")
                try store.fixtureCreateDocument(document)
                XCTAssertEqual(try store.readDocument(owner), document)
            case .coreData:
                let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
                defer { try? store.close() }
                store.omitNextOccurrencePayload = true
                XCTAssertThrowsError(try store.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence)
                }
                XCTAssertEqual(try store.operation { try store.rows("ObjectRoot", context: $0).count }, 0)
                try store.fixtureCreateDocument(document)
                XCTAssertEqual(try store.readDocument(owner), document)
            }
        }
    }

    func testDocumentUpdateFailurePreservesCompletePayloadAndRevision() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let original = try DocumentPersistenceExamples.rich(DocumentExamples.record)
            let edit = DocumentEdit.remove(DocumentExamples.block(11))
            switch engine {
            case .grdb:
                let store = try fixture.open(); defer { try? store.close() }
                try store.fixtureCreateDocument(original)
                try fixture.sql("CREATE TRIGGER fail_document_update AFTER UPDATE ON documents BEGIN SELECT RAISE(ABORT,'synthetic'); END")
                XCTAssertThrowsError(try store.fixtureApplyDocument([edit], context: DocumentExamples.context())) {
                    XCTAssertEqual($0 as? DocumentPersistenceError, .invalidDocument)
                }
                XCTAssertEqual(try store.readDocument(original.owner), original)
            case .coreData:
                let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
                defer { try? store.close() }
                try store.fixtureCreateDocument(original); store.omitNextDocumentPayload = true
                XCTAssertThrowsError(try store.fixtureApplyDocument([edit], context: DocumentExamples.context())) {
                    XCTAssertEqual($0 as? DocumentPersistenceError, .invalidDocument)
                }
                XCTAssertEqual(try store.readDocument(original.owner), original)
            }
        }
    }

    func testCorruptOrWrongOwnerPayloadCannotBecomeEmptyBodyOnReadUpdateOrReopen() throws {
        for engine in PersistenceEngine.allCases {
            for wrongKind in [false, true] {
                let fixture = try TaskStoreExamples()
                let original = try DocumentPersistenceExamples.rich(DocumentExamples.record)
                let store = try DocumentPersistenceExamples.open(engine, root: fixture.root)
                defer { try? store.close() }
                try store.documents.fixtureCreateDocument(original)
                var data = Data([0, 1])
                if wrongKind {
                    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: TaskSnapshotCoding.encode(original)) as? [String: Any])
                    json["kind"] = "taskDescription"
                    data = try JSONSerialization.data(withJSONObject: json)
                }
                try replacePayload(data, engine: engine, fixture: fixture)
                XCTAssertThrowsError(try store.documents.readDocument(original.owner)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
                XCTAssertThrowsError(try store.documents.fixtureApplyDocument([.remove(DocumentExamples.block(0))], context: DocumentExamples.context())) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
                }
                XCTAssertThrowsError(try DocumentPersistenceExamples.open(engine, root: fixture.root)) {
                    XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
                }
                XCTAssertEqual(original.revision, ContractExamples.revision)
            }
        }
    }

    private func replacePayload(_ data: Data, engine: PersistenceEngine, fixture: TaskStoreExamples) throws {
        switch engine {
        case .grdb:
            let external = try DatabaseQueue(path: fixture.url.path); defer { try? external.close() }
            try external.write { try $0.execute(sql: "UPDATE documents SET payload=?", arguments: [data]) }
        case .coreData:
            let external = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
            defer { try? external.close() }
            let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = external.coordinator
            try context.performAndWait {
                for row in try external.rows("Document", context: context) { row.setValue(data, forKey: "payload") }
                try context.save()
            }
        }
    }
}

import ApplicationCore
import CoreData
@testable import CoreDataCandidate
import Domain
import Foundation
import GRDB
import TaskStoreCoding
import XCTest

final class CoreDataCandidateTests: XCTestCase {
    func testNativeEntityValidationRequiresParentDespiteEngineOptionalInverse() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let original = try DomainExamples.occurrence()
        try store.createTask(DomainExamples.definition(), occurrence: original)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = store.coordinator; context.mergePolicy = NSMergePolicy.error
        try context.performAndWait {
            let parent = try XCTUnwrap(store.taskRecord(original.reference.task, context: context))
            let child = NSEntityDescription.insertNewObject(forEntityName: "Occurrence", into: context)
            child.setValue(original.reference.task.library.rawValue.uuidString, forKey: "library")
            child.setValue(original.reference.task.object.rawValue.uuidString, forKey: "task")
            child.setValue(DomainExamples.numberedObject(50).object.rawValue.uuidString, forKey: "occurrence")
            child.setValue(original.revision.rawValue.uuidString, forKey: "revision")
            child.setValue(try TaskSnapshotCoding.encode(original), forKey: "payload")
            XCTAssertFalse(parent.isDeleted)
            XCTAssertThrowsError(try context.save()) { XCTAssertEqual(TemporaryCoreDataTaskStore.mapped($0) as? TaskPersistenceError, .invalidOccurrence) }
            context.rollback()
        }
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }

    func testReadOnlyCoordinatorAdmissionDoesNotInitializeForeignSQLite() throws {
        let fixture = try TaskStoreExamples()
        let original = try DomainExamples.occurrence()
        let grdb = try PersistenceContractExamples.open(.grdb, at: fixture.root)
        try grdb.port.createTask(DomainExamples.definition(), occurrence: original)
        try grdb.close()
        let evidence = try GRDBContractEvidence(url: fixture.url)
        defer { try? evidence.close() }
        let before = try evidence.state()
        let probe = NSPersistentStoreCoordinator(managedObjectModel: CoreDataModel.make())
        defer { for store in probe.persistentStores { try? probe.remove(store) } }
        XCTAssertThrowsError(try probe.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: fixture.url,
            options: [NSReadOnlyPersistentStoreOption: true, NSMigratePersistentStoresAutomaticallyOption: false,
                      NSInferMappingModelAutomaticallyOption: false]))
        XCTAssertEqual(try evidence.state(), before)
        let reopened = try PersistenceContractExamples.open(.grdb, at: fixture.root)
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.port.readOccurrence(original.reference), original)
    }

    func testIndependentContextsAndCoordinatorsRejectActualOptimisticSaveConflict() throws {
        let fixture = try TaskStoreExamples()
        let first = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        let original = try DomainExamples.occurrence()
        try first.createTask(DomainExamples.definition(), occurrence: original)
        let second = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? first.close(); try? second.close() }
        XCTAssertFalse(first.coordinator === second.coordinator)
        let contexts = [first, second].map { store in
            let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = store.coordinator; context.mergePolicy = NSMergePolicy.error
            context.stalenessInterval = 0
            return context
        }
        // 两个保存候选均在首个 save 前读取相同基线；不是把顺序 fetch 的 stale 检查冒充保存冲突。
        for index in contexts.indices {
            try contexts[index].performAndWait {
                let store = index == 0 ? first : second
                let row = try XCTUnwrap(store.occurrenceRecord(original.reference, context: contexts[index]))
                XCTAssertEqual(row.value(forKey: "revision") as? String, original.revision.rawValue.uuidString)
                let candidate = try original.applying(index == 0 ? .complete : .cancel,
                    context: DomainExamples.edit(), fact: DomainExamples.fact(500)).occurrence
                row.setValue(candidate.revision.rawValue.uuidString, forKey: "revision")
                row.setValue(try TaskSnapshotCoding.encode(candidate), forKey: "payload")
            }
        }
        try contexts[0].performAndWait { try contexts[0].save() }
        XCTAssertThrowsError(try contexts[1].performAndWait { try contexts[1].save() }) {
            let native = $0 as NSError
            XCTAssertTrue([NSManagedObjectMergeError, NSPersistentStoreSaveConflictsError].contains(native.code))
            XCTAssertEqual(TemporaryCoreDataTaskStore.mapped($0) as? TaskPersistenceError, .staleRevision)
        }
        contexts[1].performAndWait { contexts[1].rollback() }
        let saved = try XCTUnwrap(first.readOccurrence(original.reference))
        XCTAssertEqual(saved.state, .completed)
        XCTAssertEqual(saved.facts.map(\.command), [.complete])
        XCTAssertEqual(try second.readOccurrence(original.reference), saved)
    }

    func testNativeUniquenessConstraintDoesNotMergeDuplicateObjectSilently() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let original = try DomainExamples.occurrence()
        try store.createTask(DomainExamples.definition(), occurrence: original)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = store.coordinator; context.mergePolicy = NSMergePolicy.error
        try context.performAndWait {
            let current = try XCTUnwrap(store.taskRecord(original.reference.task, context: context))
            let duplicate = NSEntityDescription.insertNewObject(forEntityName: "Task", into: context)
            for key in ["library", "object", "revision", "payload", "scope", "root"] { duplicate.setValue(current.value(forKey: key), forKey: key) }
            XCTAssertThrowsError(try context.save()) {
                XCTAssertEqual(TemporaryCoreDataTaskStore.mapped($0) as? TaskPersistenceError, .duplicateIdentity)
            }
            context.rollback()
        }
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }

    func testNativeDenyDeletePreventsParentRemovalWithLiveOccurrence() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let original = try DomainExamples.occurrence()
        try store.createTask(DomainExamples.definition(), occurrence: original)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = store.coordinator; context.mergePolicy = NSMergePolicy.error
        try context.performAndWait {
            context.delete(try XCTUnwrap(store.taskRecord(original.reference.task, context: context)))
            XCTAssertThrowsError(try context.save()) {
                XCTAssertEqual(TemporaryCoreDataTaskStore.mapped($0) as? TaskPersistenceError, .invalidOccurrence)
            }
            context.rollback()
        }
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }

    func testUnknownMetadataFormatAndNonStoreFileAreRejectedWithoutRebuilding() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        try store.close()
        var metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: fixture.url, options: nil)
        metadata[CoreDataModel.formatKey] = 99
        try NSPersistentStoreCoordinator.setMetadata(metadata, forPersistentStoreOfType: NSSQLiteStoreType, at: fixture.url, options: nil)
        let before = try Data(contentsOf: fixture.url)
        XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.url), before)
        let invalid = try TaskStoreExamples()
        let bytes = Data("synthetic non-store".utf8)
        try bytes.write(to: invalid.url)
        XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: invalid.root, scope: DomainExamples.scope)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore)
        }
        XCTAssertEqual(try Data(contentsOf: invalid.url), bytes)
    }

    func testCoreDataLocationRejectsTraversalAndSymlinkEscape() throws {
        let fixture = try TaskStoreExamples()
        XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, filename: "../escape.sqlite", scope: DomainExamples.scope)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidLocation)
        }
        let elsewhere = try TaskStoreExamples()
        let sentinel = elsewhere.url
        let bytes = Data("synthetic sentinel".utf8)
        try bytes.write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: fixture.url, withDestinationURL: sentinel)
        XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidLocation)
        }
        XCTAssertEqual(try Data(contentsOf: sentinel), bytes)
    }

    func testDeclaredStoreConfigurationAndPersistentJournalAreMeasuredWithoutPrivateHandle() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let persistent = try XCTUnwrap(store.coordinator.persistentStores.first)
        XCTAssertEqual(persistent.type, NSSQLiteStoreType)
        let options = try XCTUnwrap(persistent.options?[NSSQLitePragmasOption] as? [String: String])
        XCTAssertEqual(options, ["journal_mode": "WAL", "synchronous": "FULL"])
        let framework = Bundle(for: NSManagedObject.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unavailable"
        var configuration = Configuration(); configuration.readonly = true
        let independent = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? independent.close() }
        let journal = try independent.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        XCTAssertEqual(journal, "wal")
        let evidence = "CoreData candidate framework=\(framework) type=\(persistent.type) declared_pragmas=\(options) persistent_journal=\(journal ?? "unavailable"); native SQLite source_id/writer synchronous unavailable via public API\n"
        try FileHandle.standardError.write(contentsOf: Data(evidence.utf8))
    }

    func testMandatoryPropertySaveFailureRollsBackBothInsertedObjects() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let definition = try DomainExamples.definition()
        let original = try DomainExamples.occurrence()
        store.omitNextOccurrencePayload = true
        XCTAssertThrowsError(try store.createTask(definition, occurrence: original)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence)
        }
        XCTAssertNil(try store.readDefinition(original.reference.task))
        XCTAssertNil(try store.readOccurrence(original.reference))
        try store.createTask(definition, occurrence: original)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }
}

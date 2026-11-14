import ApplicationCore
import CoreContracts
import CoreData
@testable import CoreDataCandidate
import Domain
import Dispatch
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class StorageJournalTests: XCTestCase {
    private final class Attempts: @unchecked Sendable {
        let lock = NSLock()
        var saved = 0
        var failed: [TaskPersistenceError] = []
        func success() { lock.lock(); defer { lock.unlock() }; saved += 1 }
        func failure(_ error: Error) { lock.lock(); defer { lock.unlock() }; failed.append(error as? TaskPersistenceError ?? .unavailable) }
    }

    func testExplicitDeleteConcurrentCASAndExistingCorruptionRemainRejected() throws {
        let fixture = try TaskStoreExamples()
        let first = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, journal: .rollbackDelete)
        let original = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try first.fixtureCreateDocument(original)
        let second = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, journal: .rollbackDelete)
        defer { try? first.close(); try? second.close() }
        let attempts = Attempts()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                _ = try (index == 0 ? first : second).fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "DELETE cas=\(index)")],
                    context: DocumentExamples.context())
                attempts.success()
            } catch { attempts.failure(error) }
        }
        XCTAssertEqual(attempts.saved, 1)
        XCTAssertEqual(attempts.failed, [.staleRevision])
        let saved = try XCTUnwrap(first.readDocument(original.owner))
        XCTAssertEqual(try second.readDocument(original.owner), saved)
        var configuration = Configuration(); configuration.foreignKeysEnabled = false
        let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? external.close() }
        try external.write { try $0.execute(sql: "DELETE FROM objects") }
        XCTAssertThrowsError(try first.readDocument(original.owner)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try second.fixtureApplyDocument([], context: DocumentExamples.context(expected: saved.revision))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testDeleteTransactionFailureRollsBackAndDefaultWALDoesNotSilentlySwitchFile() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, journal: .rollbackDelete)
        try fixture.sql("CREATE TRIGGER fail_delete_experiment BEFORE INSERT ON documents BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))) {
            XCTAssertEqual($0 as? DocumentPersistenceError, .invalidDocument)
        }
        XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects") }, 0)
        try store.close()
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
    }

    func testExplicitGRDBDeleteUsesRealPortAndPreservesCASAndDurableValues() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, journal: .rollbackDelete)
        try store.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try store.fixtureCreateDocument(document)
        try store.queue.read {
            XCTAssertEqual(try String.fetchOne($0, sql: "PRAGMA journal_mode"), "delete")
            XCTAssertEqual(try Int.fetchOne($0, sql: "PRAGMA synchronous"), 2)
            XCTAssertEqual(try Int.fetchOne($0, sql: "PRAGMA foreign_keys"), 1)
        }
        let mutation = try store.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "DELETE 字面\n")], context: DocumentExamples.context())
        XCTAssertEqual(mutation.document.revision, ContractExamples.nextRevision)
        XCTAssertThrowsError(try store.fixtureApplyDocument([], context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        try store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, journal: .rollbackDelete)
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readDocument(document.owner), mutation.document)
    }

    func testInternalCoreDataDeleteExperimentCannotProvidePinnedCreationContract() throws {
        let fixture = try TaskStoreExamples()
        let first = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, experimentalJournal: .rollbackDelete)
        let second = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, experimentalJournal: .rollbackDelete)
        defer { try? first.close(); try? second.close() }
        let pending = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        pending.persistentStoreCoordinator = first.coordinator; pending.mergePolicy = NSMergePolicy.error
        let owner = DocumentOwner(object: ContractExamples.task, kind: .record)
        let document = try DocumentPersistenceExamples.rich(owner)
        try pending.performAndWait {
            let root = try first.createRoot(owner.object, kind: "record", context: pending)
            let row = NSEntityDescription.insertNewObject(forEntityName: "Document", into: pending)
            row.setValue(owner.object.library.rawValue.uuidString, forKey: "library")
            row.setValue(owner.object.object.rawValue.uuidString, forKey: "object"); row.setValue("record", forKey: "kind")
            row.setValue(document.revision.rawValue.uuidString, forKey: "revision")
            row.setValue(try TaskSnapshotCoding.encode(document), forKey: "payload")
            row.setValue(root, forKey: "root"); row.setValue(try first.scopeRecord(pending), forKey: "scope")
        }
        try second.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
        var configuration = Configuration(); configuration.readonly = true
        let observer = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? observer.close() }
        let actual = try observer.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        XCTAssertEqual(actual, "delete")
        let native = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        native.persistentStoreCoordinator = first.coordinator
        try native.performAndWait {
            do {
                try native.setQueryGenerationFrom(.current)
                _ = try first.scopeRecord(native)
                XCTFail("若未来平台支持 DELETE pinned 读取，应重新审查此实验结论")
            } catch {
                let error = error as NSError
                XCTAssertEqual(error.domain, "NSSQLiteErrorDomain")
                XCTAssertEqual(error.code, 14)
                let line = "CoreData DELETE native pinned read rejected domain=\(error.domain) code=\(error.code)\n"
                try FileHandle.standardError.write(contentsOf: Data(line.utf8))
            }
        }
        try pending.performAndWait {
            XCTAssertThrowsError(try first.validateRelations(pending)) { error in
                let line = "CoreData DELETE healthy creation classification=\(String(reflecting: error)); expected WAL contract staleRevision\n"
                try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                // 这是不兼容的实测反例，不是可接受的健康创建错误；因此 DELETE 不进入公开候选初始化。
                XCTAssertEqual(error as? TaskPersistenceError, .corruptRecord)
            }
            pending.rollback()
        }
        XCTAssertEqual(try second.readDefinition(ContractExamples.task), try DomainExamples.definition())
    }
}

import ApplicationCore
import CoreContracts
import CoreData
@testable import CoreDataCandidate
import Dispatch
import Domain
import Foundation
import TaskStoreCoding
import XCTest

final class DocumentConcurrencyTests: XCTestCase {
    func testPendingRootAndNewlyCommittedCompetitorAreStalePlanNotStoredCorruption() throws {
        let fixture = try TaskStoreExamples()
        let first = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        let second = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? first.close(); try? second.close() }
        let owner = DocumentOwner(object: ContractExamples.task, kind: .record)
        let document = try DocumentPersistenceExamples.rich(owner)
        let pending = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        pending.persistentStoreCoordinator = first.coordinator; pending.mergePolicy = NSMergePolicy.error
        try pending.performAndWait {
            let root = try first.createRoot(owner.object, kind: "record", context: pending)
            let row = NSEntityDescription.insertNewObject(forEntityName: "Document", into: pending)
            row.setValue(owner.object.library.rawValue.uuidString, forKey: "library")
            row.setValue(owner.object.object.rawValue.uuidString, forKey: "object"); row.setValue("record", forKey: "kind")
            row.setValue(document.revision.rawValue.uuidString, forKey: "revision")
            row.setValue(try TaskSnapshotCoding.encode(document), forKey: "payload")
            row.setValue(root, forKey: "root"); row.setValue(try first.scopeRecord(pending), forKey: "scope")
        }
        let definition = try DomainExamples.definition(), occurrence = try DomainExamples.occurrence()
        try second.createTask(definition, occurrence: occurrence)
        try pending.performAndWait {
            let roots = try first.rows("ObjectRoot", context: pending)
            XCTAssertEqual(roots.count, 2)
            XCTAssertEqual(roots.filter(\.isInserted).count, 1)
            XCTAssertThrowsError(try first.validateRelations(pending)) { XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision) }
            pending.rollback()
        }
        XCTAssertEqual(try first.readDefinition(ContractExamples.task), definition)
        XCTAssertEqual(try second.readOccurrence(occurrence.reference), occurrence)
    }

    func testPendingCandidateDoesNotMaskGenuinelyCorruptCommittedRoot() throws {
        let fixture = try TaskStoreExamples()
        let first = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        let second = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? first.close(); try? second.close() }
        let pending = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        pending.persistentStoreCoordinator = first.coordinator; pending.mergePolicy = NSMergePolicy.error
        try pending.performAndWait { _ = try first.createRoot(ContractExamples.task, kind: "record", context: pending) }
        try second.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
        let external = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        external.persistentStoreCoordinator = second.coordinator
        try external.performAndWait {
            for row in try second.rows("Occurrence", context: external) { external.delete(row) }
            external.processPendingChanges()
            for row in try second.rows("Task", context: external) { external.delete(row) }
            try external.save()
        }
        try pending.performAndWait {
            let roots = try first.rows("ObjectRoot", context: pending)
            XCTAssertEqual(roots.count, 2)
            XCTAssertEqual(roots.filter(\.isInserted).count, 1)
            XCTAssertThrowsError(try first.rootRecord(ContractExamples.task, context: pending)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
            }
            pending.rollback()
        }
        XCTAssertThrowsError(try second.readDefinition(ContractExamples.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    private final class Results: @unchecked Sendable {
        let lock = NSLock()
        var successes: [String] = []
        var failures: [Error] = []
        func success(_ label: String) { lock.lock(); defer { lock.unlock() }; successes.append(label) }
        func failure(_ error: Error) { lock.lock(); defer { lock.unlock() }; failures.append(error) }
    }

    func testDocumentExpectedRevisionCASOnIndependentConnectionsAndCoordinators() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let first = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            try first.documents.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
            let second = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            defer { try? first.close(); try? second.close() }
            let results = Results()
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    let text = index == 0 ? "第一候选" : "第二候选"
                    let result = try (index == 0 ? first : second).documents.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), text)],
                        context: DocumentExamples.context())
                    if case .changed = result { results.success(text) } else { results.failure(TaskPersistenceError.unavailable) }
                } catch { results.failure(error) }
            }
            XCTAssertEqual(results.successes.count, 1)
            XCTAssertEqual(results.failures.count, 1)
            XCTAssertEqual(results.failures.first as? TaskPersistenceError, .staleRevision)
            let saved = try XCTUnwrap(first.documents.readDocument(DocumentExamples.record))
            XCTAssertEqual(saved.revision, ContractExamples.nextRevision)
            XCTAssertEqual(try saved.text(at: .init(owner: saved.owner.object, position: .block(DocumentExamples.block(0)))), results.successes.first)
            XCTAssertEqual(try second.documents.readDocument(DocumentExamples.record), saved)
            XCTAssertEqual(saved.relations.count, 3)
        }
    }

    func testConcurrentTaskAndRecordCreationCannotBothOwnSameObjectID() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let first = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            let second = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            defer { try? first.close(); try? second.close() }
            let recordOwner = DocumentOwner(object: ContractExamples.task, kind: .record)
            let document = try DocumentPersistenceExamples.rich(recordOwner)
            let definition = try DomainExamples.definition(), occurrence = try DomainExamples.occurrence()
            let results = Results()
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    if index == 0 { try first.tasks.createTask(definition, occurrence: occurrence) }
                    else { try second.documents.fixtureCreateDocument(document) }
                    results.success(index == 0 ? "task" : "record")
                } catch { results.failure(error) }
            }
            XCTAssertEqual(results.successes.count, 1)
            XCTAssertEqual(results.failures.count, 1)
            let error = try XCTUnwrap(results.failures.first)
            let diagnostic = "Cross-kind collision engine=\(engine) loser=\(String(reflecting: error))\n"
            try FileHandle.standardError.write(contentsOf: Data(diagnostic.utf8))
            XCTAssertTrue(error as? TaskPersistenceError == .duplicateIdentity || error as? TaskPersistenceError == .staleRevision ||
                          error as? DocumentPersistenceError == .wrongOwnerKind)
            if results.successes.first == "task" {
                XCTAssertEqual(try first.tasks.readDefinition(ContractExamples.task), definition)
                XCTAssertThrowsError(try first.documents.readDocument(recordOwner)) { XCTAssertEqual($0 as? DocumentPersistenceError, .wrongOwnerKind) }
            } else {
                XCTAssertEqual(try second.documents.readDocument(recordOwner), document)
                XCTAssertThrowsError(try second.tasks.readDefinition(ContractExamples.task)) {
                    XCTAssertEqual($0 as? DocumentPersistenceError, .wrongOwnerKind)
                }
            }
        }
    }

    func testNativeCoreDataRootConstraintRejectsCrossKindDuplicateWithinOneSave() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = store.coordinator; context.mergePolicy = NSMergePolicy.error
        try context.performAndWait {
            for kind in ["task", "record"] {
                let row = NSEntityDescription.insertNewObject(forEntityName: "ObjectRoot", into: context)
                row.setValue(ContractExamples.library.rawValue.uuidString, forKey: "library")
                row.setValue(ContractExamples.task.object.rawValue.uuidString, forKey: "object")
                row.setValue(kind, forKey: "kind"); row.setValue(try store.scopeRecord(context), forKey: "scope")
            }
            XCTAssertThrowsError(try context.save()) { XCTAssertEqual(TemporaryCoreDataTaskStore.mapped($0) as? TaskPersistenceError, .duplicateIdentity) }
            context.rollback()
        }
        XCTAssertEqual(try store.operation { try store.rows("ObjectRoot", context: $0).count }, 0)
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(.init(object: ContractExamples.task, kind: .record)))
    }
}

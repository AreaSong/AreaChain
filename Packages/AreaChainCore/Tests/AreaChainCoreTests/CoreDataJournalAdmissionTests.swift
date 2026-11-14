import ApplicationCore
import CoreContracts
import CoreData
@testable import CoreDataCandidate
import Domain
import Foundation
import GRDB
import TaskStoreCoding
import XCTest

final class CoreDataJournalAdmissionTests: XCTestCase {
    private struct LogicalState: Equatable {
        let definition: TaskDefinition
        let occurrence: TaskOccurrence
        let document: ContentDocument
        let roots: [String]
    }

    func testDeleteFileRejectsDefaultWALAndKeepsOriginalModeAndValues() throws {
        try rejectMismatch(original: .rollbackDelete, requested: .wal)
    }

    func testWALFileRejectsInternalDeleteAndKeepsOriginalModeAndValues() throws {
        try rejectMismatch(original: .wal, requested: .rollbackDelete)
    }

    func testLiveWALRejectsWrongModeBeforeWriteConnectionAndPreservesWAL() throws {
        let fixture = try TaskStoreExamples()
        let store = try seeded(fixture, mode: .wal)
        defer { try? store.close() }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(before.wal?.count ?? 0, 0)
        XCTAssertThrowsError(try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope,
            experimentalJournal: .rollbackDelete)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        XCTAssertEqual(try store.readDocument(DocumentExamples.record), try DocumentPersistenceExamples.rich(DocumentExamples.record))
    }

    private func rejectMismatch(original: TemporaryCoreDataTaskStore.JournalMode,
                                requested: TemporaryCoreDataTaskStore.JournalMode) throws {
        let fixture = try TaskStoreExamples()
        let store = try seeded(fixture, mode: original)
        try store.close()
        let logical = try logicalState(fixture)
        let bytes = try CandidateFileBytes(fixture.url)
        var unexpectedlyOpened: TemporaryCoreDataTaskStore?
        do {
            if requested == .wal { unexpectedlyOpened = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope) }
            else {
                unexpectedlyOpened = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope,
                    experimentalJournal: requested)
            }
            XCTFail("错模式必须在写连接前拒绝")
        } catch { XCTAssertEqual(error as? TaskPersistenceError, .unsupportedStore) }
        try unexpectedlyOpened?.close()
        XCTAssertEqual(try CandidateFileBytes(fixture.url), bytes)
        let observed = try actualMode(fixture)
        XCTAssertEqual(observed, original.rawValue.lowercased())
        guard observed == original.rawValue.lowercased() else { return }
        XCTAssertEqual(try logicalState(fixture), logical)
        let reopened = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, experimentalJournal: original)
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readDocument(DocumentExamples.record), logical.document)
        XCTAssertEqual(try reopened.readDefinition(ContractExamples.task), logical.definition)
        XCTAssertEqual(try reopened.readOccurrence(logical.occurrence.reference), logical.occurrence)
    }

    private func seeded(_ fixture: TaskStoreExamples, mode: TemporaryCoreDataTaskStore.JournalMode) throws -> TemporaryCoreDataTaskStore {
        let store = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, experimentalJournal: mode)
        try store.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
        return store
    }

    private func actualMode(_ fixture: TaskStoreExamples) throws -> String? {
        var configuration = Configuration(); configuration.readonly = true
        let observer = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? observer.close() }
        return try observer.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
    }

    private func logicalState(_ fixture: TaskStoreExamples) throws -> LogicalState {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: CoreDataModel.make())
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: fixture.url,
            options: [NSReadOnlyPersistentStoreOption: true,
                      NSMigratePersistentStoresAutomaticallyOption: false, NSInferMappingModelAutomaticallyOption: false])
        defer { try? coordinator.remove(store) }
        XCTAssertTrue(store.isReadOnly)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            func rows(_ name: String) throws -> [NSManagedObject] { try context.fetch(NSFetchRequest<NSManagedObject>(entityName: name)) }
            let tasks = try rows("Task"), occurrences = try rows("Occurrence"), documents = try rows("Document")
            XCTAssertEqual(tasks.count, 1); XCTAssertEqual(occurrences.count, 1); XCTAssertEqual(documents.count, 1)
            let definition = try TaskSnapshotCoding.definition(from: XCTUnwrap(tasks.first?.value(forKey: "payload") as? Data))
            let occurrence = try TaskSnapshotCoding.occurrence(from: XCTUnwrap(occurrences.first?.value(forKey: "payload") as? Data))
            let document = try TaskSnapshotCoding.document(from: XCTUnwrap(documents.first?.value(forKey: "payload") as? Data))
            let roots = try rows("ObjectRoot").map { row in
                [row.value(forKey: "library") as? String ?? "nil", row.value(forKey: "object") as? String ?? "nil",
                 row.value(forKey: "kind") as? String ?? "nil"].joined(separator: ":")
            }.sorted()
            return LogicalState(definition: definition, occurrence: occurrence, document: document, roots: roots)
        }
    }
}

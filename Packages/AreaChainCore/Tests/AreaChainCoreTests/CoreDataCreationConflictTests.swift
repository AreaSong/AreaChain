import ApplicationCore
import CoreContracts
import CoreData
@testable import CoreDataCandidate
import Domain
import Foundation
import TaskStoreCoding
import XCTest

final class CoreDataCreationConflictTests: XCTestCase {
    private enum Kind: String { case task, record }
    private enum Damage { case none, payload, missingOwner }

    func testRecordPendingRecordCommittedIsStale() throws { try check(pending: .record, committed: .record, expected: .staleRevision) }
    func testTaskPendingTaskCommittedIsStale() throws { try check(pending: .task, committed: .task, expected: .staleRevision) }
    func testRecordPendingTaskCommittedIsStale() throws { try check(pending: .record, committed: .task, expected: .staleRevision) }
    func testTaskPendingRecordCommittedIsStale() throws { try check(pending: .task, committed: .record, expected: .staleRevision) }
    func testPendingRecordDoesNotMaskStoredRecordPayloadCorruption() throws {
        try check(pending: .record, committed: .record, damage: .payload, expected: .corruptRecord)
    }
    func testPendingTaskDoesNotMaskStoredTaskPayloadCorruption() throws {
        try check(pending: .task, committed: .task, damage: .payload, expected: .corruptRecord)
    }
    func testPendingRecordDoesNotMaskMissingStoredRecordOwner() throws {
        try check(pending: .record, committed: .record, damage: .missingOwner, expected: .corruptRecord)
    }

    private func check(pending kind: Kind, committed: Kind, damage: Damage = .none, expected: TaskPersistenceError) throws {
        let fixture = try TaskStoreExamples()
        let first = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        let second = try TemporaryCoreDataTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? first.close(); try? second.close() }
        let pending = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        pending.persistentStoreCoordinator = first.coordinator; pending.mergePolicy = NSMergePolicy.error
        try stage(kind, store: first, context: pending)
        let record = try DocumentPersistenceExamples.rich(.init(object: ContractExamples.task, kind: .record))
        if committed == .record { try second.fixtureCreateDocument(record) }
        else { try second.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence()) }
        if damage != .none { try damageStored(damage, kind: committed, store: second) }
        try pending.performAndWait {
            let roots = try first.rows("ObjectRoot", context: pending)
            XCTAssertEqual(roots.count, 2)
            XCTAssertEqual(roots.filter(\.isInserted).count, 1)
            XCTAssertThrowsError(try first.validateRelations(pending)) { XCTAssertEqual($0 as? TaskPersistenceError, expected) }
            pending.rollback()
        }
        if damage == .none {
            if committed == .record { XCTAssertEqual(try second.readDocument(record.owner), record) }
            else { XCTAssertEqual(try second.readOccurrence(DomainExamples.occurrence().reference), try DomainExamples.occurrence()) }
        }
    }

    private func stage(_ kind: Kind, store: TemporaryCoreDataTaskStore, context: NSManagedObjectContext) throws {
        let record = try DocumentPersistenceExamples.rich(.init(object: ContractExamples.task, kind: .record))
        let definition = try DomainExamples.definition(), occurrence = try DomainExamples.occurrence()
        try context.performAndWait {
            let root = try store.createRoot(ContractExamples.task, kind: kind.rawValue, context: context)
            let scope = try store.scopeRecord(context)
            let row = NSEntityDescription.insertNewObject(forEntityName: kind == .task ? "Task" : "Document", into: context)
            row.setValue(ContractExamples.library.rawValue.uuidString, forKey: "library")
            row.setValue(ContractExamples.task.object.rawValue.uuidString, forKey: "object")
            row.setValue(root, forKey: "root"); row.setValue(scope, forKey: "scope")
            if kind == .record {
                row.setValue("record", forKey: "kind"); row.setValue(record.revision.rawValue.uuidString, forKey: "revision")
                row.setValue(try TaskSnapshotCoding.encode(record), forKey: "payload")
            } else {
                row.setValue(definition.reference.revision.rawValue.uuidString, forKey: "revision")
                row.setValue(try TaskSnapshotCoding.encode(definition), forKey: "payload")
                let child = NSEntityDescription.insertNewObject(forEntityName: "Occurrence", into: context)
                child.setValue(ContractExamples.library.rawValue.uuidString, forKey: "library")
                child.setValue(ContractExamples.task.object.rawValue.uuidString, forKey: "task")
                child.setValue(occurrence.reference.occurrence.rawValue.uuidString, forKey: "occurrence")
                child.setValue(occurrence.revision.rawValue.uuidString, forKey: "revision")
                child.setValue(try TaskSnapshotCoding.encode(occurrence), forKey: "payload"); child.setValue(row, forKey: "parent")
            }
        }
    }

    private func damageStored(_ damage: Damage, kind: Kind, store: TemporaryCoreDataTaskStore) throws {
        let external = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        external.persistentStoreCoordinator = store.coordinator
        try external.performAndWait {
            for row in try store.rows(kind == .record ? "Document" : "Task", context: external) {
                if damage == .payload { row.setValue(Data([0, 1]), forKey: "payload") }
                else { external.delete(row) }
            }
            try external.save()
        }
    }
}

import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation
import TaskStoreCoding

extension TemporaryCoreDataTaskStore {
    public func readDefinition(_ reference: ObjectRef) throws -> TaskDefinition? {
        try validate(reference)
        return try operation { context in
            guard let row = try taskRecord(reference, context: context) else { return nil }
            return try definition(row, reference: reference)
        }
    }

    public func readOccurrence(_ reference: OccurrenceRef) throws -> TaskOccurrence? {
        try validate(reference.task)
        return try operation { context in
            _ = try self.taskRecord(reference.task, context: context)
            return try self.occurrenceRecord(reference, context: context).map { try self.occurrence($0, reference: reference, context: context) }
        }
    }

    func rows(_ entity: String, predicate: NSPredicate? = nil, context: NSManagedObjectContext) throws -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = predicate; request.returnsObjectsAsFaults = false
        request.shouldRefreshRefetchedObjects = !context.hasChanges
        return try context.fetch(request)
    }

    func scopeRecord(_ context: NSManagedObjectContext) throws -> NSManagedObject {
        let records = try rows("Scope", context: context)
        guard records.count == 1, let row = records.first, row.value(forKey: "key") as? String == "bound",
              row.value(forKey: "library") as? String == scope.library.rawValue.uuidString,
              (row.value(forKey: "format") as? NSNumber)?.intValue == 2 else { throw TaskPersistenceError.corruptRecord }
        context.detectConflicts(for: row)
        return row
    }

    func taskRecord(_ reference: ObjectRef, context: NSManagedObjectContext) throws -> NSManagedObject? {
        if let root = try rootRecord(reference, context: context), root.value(forKey: "kind") as? String != "task" {
            throw DocumentPersistenceError.wrongOwnerKind
        }
        let matches = try rows("Task", predicate: NSPredicate(format: "library == %@ AND object == %@",
            reference.library.rawValue.uuidString, reference.object.rawValue.uuidString), context: context)
        guard let row = try creationCandidate(matches, context: context) else {
            guard try rootRecord(reference, context: context) == nil else { throw TaskPersistenceError.corruptRecord }
            return nil
        }
        guard let parent = row.value(forKey: "scope") as? NSManagedObject, parent.objectID == (try scopeRecord(context)).objectID else {
            throw TaskPersistenceError.corruptRecord
        }
        guard let root = try rootRecord(reference, context: context),
              (row.value(forKey: "root") as? NSManagedObject)?.objectID == root.objectID else { throw TaskPersistenceError.corruptRecord }
        context.detectConflicts(for: row)
        return row
    }

    func occurrenceRecord(_ reference: OccurrenceRef, context: NSManagedObjectContext) throws -> NSManagedObject? {
        let matches = try rows("Occurrence", predicate: NSPredicate(format: "library == %@ AND task == %@ AND occurrence == %@",
            reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString, reference.occurrence.rawValue.uuidString), context: context)
        guard matches.count <= 1 else { throw TaskPersistenceError.corruptRecord }
        return matches.first
    }

    func definition(_ row: NSManagedObject, reference: ObjectRef) throws -> TaskDefinition {
        do {
            guard let data = row.value(forKey: "payload") as? Data else { throw TaskPersistenceError.corruptRecord }
            let value = try TaskSnapshotCoding.definition(from: data)
            guard value.reference.object == reference, value.priority == .unmarked,
                  value.reference.revision.rawValue.uuidString == row.value(forKey: "revision") as? String else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    func occurrence(_ row: NSManagedObject, reference: OccurrenceRef, context: NSManagedObjectContext) throws -> TaskOccurrence {
        do {
            guard let parent = try taskRecord(reference.task, context: context),
                  (row.value(forKey: "parent") as? NSManagedObject)?.objectID == parent.objectID,
                  let data = row.value(forKey: "payload") as? Data else { throw TaskPersistenceError.corruptRecord }
            _ = try definition(parent, reference: reference.task)
            let value = try TaskSnapshotCoding.occurrence(from: data)
            guard value.reference == reference, value.revision.rawValue.uuidString == row.value(forKey: "revision") as? String else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch let error as TaskPersistenceError where error == .staleRevision { throw error }
        catch { throw TaskPersistenceError.corruptRecord }
    }

    func validateRelations(_ context: NSManagedObjectContext) throws {
        let scopeRow = try scopeRecord(context)
        for task in try rows("Task", context: context) {
            guard task.value(forKey: "library") as? String == scope.library.rawValue.uuidString,
                  (task.value(forKey: "scope") as? NSManagedObject)?.objectID == scopeRow.objectID else { throw TaskPersistenceError.corruptRecord }
            guard let root = task.value(forKey: "root") as? NSManagedObject, root.value(forKey: "kind") as? String == "task",
                  task.value(forKey: "object") as? String == root.value(forKey: "object") as? String else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        try validateDocumentRelations(context)
        for occurrence in try rows("Occurrence", context: context) {
            guard let parent = occurrence.value(forKey: "parent") as? NSManagedObject, !parent.isDeleted,
                  occurrence.value(forKey: "library") as? String == scope.library.rawValue.uuidString,
                  occurrence.value(forKey: "task") as? String == parent.value(forKey: "object") as? String else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
}

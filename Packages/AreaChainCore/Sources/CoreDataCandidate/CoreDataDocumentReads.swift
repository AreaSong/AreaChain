import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation
import TaskStoreCoding

extension TemporaryCoreDataTaskStore {
    public func readDocument(_ owner: DocumentOwner) throws -> ContentDocument? {
        guard owner.kind != .bookmarkOffline else { throw DocumentPersistenceError.wrongOwnerKind }
        try validate(owner.object)
        return try operation { context in
            try validateDocumentOwner(owner, context: context)
            guard let row = try documentRecord(owner.object, context: context) else {
                if owner.kind == .record, try rootRecord(owner.object, context: context) != nil { throw TaskPersistenceError.corruptRecord }
                return nil
            }
            return try documentValue(row, owner: owner, context: context)
        }
    }

    func rootRecord(_ reference: ObjectRef, context: NSManagedObjectContext) throws -> NSManagedObject? {
        let matches = try rows("ObjectRoot", predicate: NSPredicate(format: "library == %@ AND object == %@",
            reference.library.rawValue.uuidString, reference.object.rawValue.uuidString), context: context)
        guard let row = try creationCandidate(matches, context: context) else { return nil }
        guard ["task", "record"].contains(row.value(forKey: "kind") as? String ?? ""),
              (row.value(forKey: "scope") as? NSManagedObject)?.objectID == (try scopeRecord(context)).objectID else {
            throw TaskPersistenceError.corruptRecord
        }
        context.detectConflicts(for: row)
        return row
    }

    func documentRecord(_ object: ObjectRef, context: NSManagedObjectContext) throws -> NSManagedObject? {
        let matches = try rows("Document", predicate: NSPredicate(format: "library == %@ AND object == %@",
            object.library.rawValue.uuidString, object.object.rawValue.uuidString), context: context)
        return try creationCandidate(matches, context: context)
    }

    func validateDocumentOwner(_ owner: DocumentOwner, context: NSManagedObjectContext) throws {
        guard owner.kind != .bookmarkOffline else { throw DocumentPersistenceError.wrongOwnerKind }
        if let root = try rootRecord(owner.object, context: context), root.value(forKey: "kind") as? String != (owner.kind == .record ? "record" : "task") {
            throw DocumentPersistenceError.wrongOwnerKind
        }
        if owner.kind == .taskDescription, try taskRecord(owner.object, context: context) == nil { throw DocumentPersistenceError.missingTask }
    }

    func documentValue(_ row: NSManagedObject, owner: DocumentOwner, context: NSManagedObjectContext) throws -> ContentDocument {
        do {
            try validateDocumentOwner(owner, context: context)
            guard let root = try rootRecord(owner.object, context: context),
                  row.value(forKey: "library") as? String == owner.object.library.rawValue.uuidString,
                  row.value(forKey: "object") as? String == owner.object.object.rawValue.uuidString,
                  (row.value(forKey: "root") as? NSManagedObject)?.objectID == root.objectID,
                  (row.value(forKey: "scope") as? NSManagedObject)?.objectID == (try scopeRecord(context)).objectID,
                  row.value(forKey: "kind") as? String == (owner.kind == .record ? "record" : "taskDescription"),
                  let data = row.value(forKey: "payload") as? Data else { throw TaskPersistenceError.corruptRecord }
            if owner.kind == .taskDescription {
                guard let task = try taskRecord(owner.object, context: context),
                      (row.value(forKey: "taskParent") as? NSManagedObject)?.objectID == task.objectID else { throw TaskPersistenceError.corruptRecord }
                _ = try definition(task, reference: owner.object)
            } else if row.value(forKey: "taskParent") != nil { throw TaskPersistenceError.corruptRecord }
            let document = try TaskSnapshotCoding.document(from: data)
            guard document.owner == owner, document.revision.rawValue.uuidString == row.value(forKey: "revision") as? String else {
                throw TaskPersistenceError.corruptRecord
            }
            return document
        } catch let error as TaskPersistenceError where error == .staleRevision { throw error }
        catch { throw TaskPersistenceError.corruptRecord }
    }
}

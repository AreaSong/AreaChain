import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation
import TaskStoreCoding

extension TemporaryCoreDataTaskStore {
    func createRoot(_ reference: ObjectRef, kind: String, context: NSManagedObjectContext) throws -> NSManagedObject {
        guard try rootRecord(reference, context: context) == nil else { throw TaskPersistenceError.duplicateIdentity }
        let row = NSEntityDescription.insertNewObject(forEntityName: "ObjectRoot", into: context)
        row.setValue(reference.library.rawValue.uuidString, forKey: "library"); row.setValue(reference.object.rawValue.uuidString, forKey: "object")
        row.setValue(kind, forKey: "kind"); row.setValue(try scopeRecord(context), forKey: "scope")
        return row
    }

    public func createDocument(_ document: ContentDocument) throws {
        try validate(document.owner.object)
        do {
            try operation(write: true) { context in
                let owner = document.owner
                try validateDocumentOwner(owner, context: context)
                guard try documentRecord(owner.object, context: context) == nil else { throw TaskPersistenceError.duplicateIdentity }
                let root: NSManagedObject
                if owner.kind == .record { root = try createRoot(owner.object, kind: "record", context: context) }
                else {
                    guard let existing = try rootRecord(owner.object, context: context) else { throw DocumentPersistenceError.missingTask }
                    root = existing
                }
                let row = NSEntityDescription.insertNewObject(forEntityName: "Document", into: context)
                row.setValue(owner.object.library.rawValue.uuidString, forKey: "library")
                row.setValue(owner.object.object.rawValue.uuidString, forKey: "object")
                row.setValue(owner.kind == .record ? "record" : "taskDescription", forKey: "kind")
                row.setValue(document.revision.rawValue.uuidString, forKey: "revision")
                row.setValue(try TaskSnapshotCoding.encode(document), forKey: "payload")
                row.setValue(try scopeRecord(context), forKey: "scope"); row.setValue(root, forKey: "root")
                if owner.kind == .taskDescription { row.setValue(try taskRecord(owner.object, context: context), forKey: "taskParent") }
            }
        } catch { throw documentError(error) }
    }

    public func applyDocument(_ edits: [DocumentEdit], context editContext: DocumentEditContext) throws -> DocumentMutation {
        try validate(editContext.owner.object)
        do {
            return try operation(write: true) { context in
                try validateDocumentOwner(editContext.owner, context: context)
                guard let row = try documentRecord(editContext.owner.object, context: context) else { throw TaskPersistenceError.missingObject }
                let current = try documentValue(row, owner: editContext.owner, context: context)
                guard current.revision == editContext.expectedRevision else { throw TaskPersistenceError.staleRevision }
                let mutation = try current.applying(edits, context: editContext)
                if case .changed(let changed) = mutation {
                    row.setValue(changed.document.revision.rawValue.uuidString, forKey: "revision")
                    row.setValue(try TaskSnapshotCoding.encode(changed.document), forKey: "payload")
                }
                return mutation
            }
        } catch { throw documentError(error) }
    }

    private func documentError(_ error: Error) -> Error {
        if Self.mapped(error) as? TaskPersistenceError == .invalidOccurrence { return DocumentPersistenceError.invalidDocument }
        return Self.mapped(error)
    }
}

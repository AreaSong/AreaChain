import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation

extension TemporaryCoreDataTaskStore {
    func validateRootKeys(_ context: NSManagedObjectContext) throws {
        for entity in ["ObjectRoot", "Task", "Document"] {
            for row in try rows(entity, context: context) {
                guard row.value(forKey: "library") as? String == scope.library.rawValue.uuidString,
                      let object = row.value(forKey: "object") as? String, UUID(uuidString: object)?.uuidString == object else {
                    throw TaskPersistenceError.corruptRecord
                }
            }
        }
    }

    func validateDocumentRelations(_ context: NSManagedObjectContext) throws {
        try validateRootKeys(context)
        try validateCreationCollisions(context)
        let scopeRow = try scopeRecord(context)
        for root in try rows("ObjectRoot", context: context) {
            guard root.value(forKey: "library") as? String == scope.library.rawValue.uuidString,
                  (root.value(forKey: "scope") as? NSManagedObject)?.objectID == scopeRow.objectID,
                  let object = root.value(forKey: "object") as? String, let uuid = UUID(uuidString: object) else {
                throw TaskPersistenceError.corruptRecord
            }
            let reference = ObjectRef(library: scope.library, object: .init(rawValue: uuid))
            switch root.value(forKey: "kind") as? String {
            case "task":
                guard try taskRecord(reference, context: context) != nil else { throw TaskPersistenceError.corruptRecord }
            case "record":
                guard let document = try documentRecord(reference, context: context), document.value(forKey: "kind") as? String == "record" else {
                    throw TaskPersistenceError.corruptRecord
                }
            default: throw TaskPersistenceError.corruptRecord
            }
        }
        for row in try rows("Document", context: context) {
            guard let library = row.value(forKey: "library") as? String, library == scope.library.rawValue.uuidString,
                  let object = row.value(forKey: "object") as? String, let uuid = UUID(uuidString: object),
                  let kind = row.value(forKey: "kind") as? String, ["record", "taskDescription"].contains(kind) else {
                throw TaskPersistenceError.corruptRecord
            }
            let owner = DocumentOwner(object: .init(library: scope.library, object: .init(rawValue: uuid)), kind: kind == "record" ? .record : .taskDescription)
            _ = try documentValue(row, owner: owner, context: context)
        }
    }
}

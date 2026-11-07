import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation

extension TemporaryCoreDataTaskStore {
    /// 先统一检查根与 owner 的身份冲突，不能由遍历顺序决定 healthy 创建竞争是否被误报为坏库。
    func validateCreationCollisions(_ context: NSManagedObjectContext) throws {
        for entity in ["ObjectRoot", "Task", "Document"] {
            let values = try rows(entity, context: context)
            var groups: [ObjectID: [NSManagedObject]] = [:]
            for row in values {
                guard let text = row.value(forKey: "object") as? String, let uuid = UUID(uuidString: text) else {
                    throw TaskPersistenceError.corruptRecord
                }
                groups[ObjectID(rawValue: uuid), default: []].append(row)
            }
            for matches in groups.values where matches.count > 1 { _ = try creationCandidate(matches, context: context) }
        }
    }

    func creationCandidate(_ matches: [NSManagedObject], context: NSManagedObjectContext) throws -> NSManagedObject? {
        guard matches.count > 1 else { return matches.first }
        let pending = matches.filter(\.isInserted), stored = matches.filter { !$0.isInserted }
        guard pending.count == 1, stored.count == 1, !pending[0].isDeleted,
              !stored[0].isUpdated, !stored[0].isDeleted,
              pending[0].managedObjectContext === context, stored[0].managedObjectContext === context,
              pending[0].entity.name == stored[0].entity.name,
              let library = stored[0].value(forKey: "library") as? String,
              let object = stored[0].value(forKey: "object") as? String,
              pending[0].value(forKey: "library") as? String == library,
              pending[0].value(forKey: "object") as? String == object else { throw TaskPersistenceError.corruptRecord }
        try validateCommittedIdentity(stored[0].objectID, library: library, object: object)
        throw TaskPersistenceError.staleRevision
    }

    private func validateCommittedIdentity(_ id: NSManagedObjectID, library: String, object: String) throws {
        let snapshot = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        snapshot.persistentStoreCoordinator = coordinator; snapshot.mergePolicy = NSMergePolicy.error; snapshot.stalenessInterval = 0
        try snapshot.performAndWait {
            defer { snapshot.reset() }
            do {
                // 独立 pinned 只读视图不含本次插入，既核真实存量完整性，也避免把候选与存量拼成错误的坏图。
                try snapshot.setQueryGenerationFrom(.current)
                let row = try snapshot.existingObject(with: id)
                guard !row.isInserted, !row.isUpdated, !row.isDeleted,
                      row.value(forKey: "library") as? String == library,
                      row.value(forKey: "object") as? String == object else { throw TaskPersistenceError.corruptRecord }
                try validateRelations(snapshot)
                try validatePersistentEntity(row, context: snapshot)
            } catch { throw TaskPersistenceError.corruptRecord }
        }
    }

    private func validatePersistentEntity(_ row: NSManagedObject, context: NSManagedObjectContext) throws {
        guard let object = row.value(forKey: "object") as? String, let uuid = UUID(uuidString: object) else {
            throw TaskPersistenceError.corruptRecord
        }
        let reference = ObjectRef(library: scope.library, object: .init(rawValue: uuid))
        switch row.entity.name {
        case "ObjectRoot":
            if row.value(forKey: "kind") as? String == "task" {
                guard let task = try taskRecord(reference, context: context) else { throw TaskPersistenceError.corruptRecord }
                _ = try definition(task, reference: reference)
            } else {
                guard let document = try documentRecord(reference, context: context) else { throw TaskPersistenceError.corruptRecord }
                _ = try documentValue(document, owner: .init(object: reference, kind: .record), context: context)
            }
        case "Task": _ = try definition(row, reference: reference)
        case "Document":
            guard let kind = row.value(forKey: "kind") as? String, ["record", "taskDescription"].contains(kind) else {
                throw TaskPersistenceError.corruptRecord
            }
            _ = try documentValue(row, owner: .init(object: reference, kind: kind == "record" ? .record : .taskDescription), context: context)
        default: throw TaskPersistenceError.corruptRecord
        }
    }
}

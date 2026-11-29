import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation
import TaskStoreCoding

extension TemporaryCoreDataTaskStore {
    public func createTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        try validate(definition.reference.object); try validate(occurrence.reference.task)
        guard occurrence.reference.task == definition.reference.object, occurrence.definitionRevision == definition.reference,
              occurrence.allowsSkipping == definition.allowsSkipping, occurrence.state == .pending, occurrence.facts.isEmpty,
              definition.availability == .active, definition.priority == .unmarked else { throw TaskPersistenceError.invalidOccurrence }
        _ = try TaskOccurrence(restoring: occurrence.snapshot)
        try operation(write: true) { context in
            guard try rootRecord(definition.reference.object, context: context) == nil else { throw TaskPersistenceError.duplicateIdentity }
            let root = try createRoot(definition.reference.object, kind: "task", context: context)
            let parent = NSEntityDescription.insertNewObject(forEntityName: "Task", into: context)
            parent.setValue(scope.library.rawValue.uuidString, forKey: "library")
            parent.setValue(definition.reference.object.object.rawValue.uuidString, forKey: "object")
            parent.setValue(definition.reference.revision.rawValue.uuidString, forKey: "revision")
            parent.setValue(try TaskSnapshotCoding.encode(definition), forKey: "payload")
            parent.setValue(try scopeRecord(context), forKey: "scope")
            parent.setValue(root, forKey: "root")
            let child = NSEntityDescription.insertNewObject(forEntityName: "Occurrence", into: context)
            child.setValue(scope.library.rawValue.uuidString, forKey: "library")
            child.setValue(occurrence.reference.task.object.rawValue.uuidString, forKey: "task")
            child.setValue(occurrence.reference.occurrence.rawValue.uuidString, forKey: "occurrence")
            child.setValue(occurrence.revision.rawValue.uuidString, forKey: "revision")
            child.setValue(try TaskSnapshotCoding.encode(occurrence), forKey: "payload")
            child.setValue(parent, forKey: "parent")
            // 窄测试故障只触发 Core Data 必需属性验证；默认不改变保存，不提供任意写入回调。
            if omitNextOccurrencePayload { child.setValue(nil, forKey: "payload"); omitNextOccurrencePayload = false }
        }
    }

    public func updateDefinition(_ replacement: TaskDefinition, expectedRevision: ObjectRevision) throws {
        try validate(replacement.reference.object)
        guard replacement.priority == .unmarked else { throw TaskPersistenceError.unsupportedStore }
        guard replacement.reference.revision != expectedRevision else { throw DomainValidation.unchangedRevision }
        try operation(write: true) { context in
            guard let row = try taskRecord(replacement.reference.object, context: context) else { throw TaskPersistenceError.missingObject }
            let current = try definition(row, reference: replacement.reference.object)
            guard current.reference.revision == expectedRevision else { throw TaskPersistenceError.staleRevision }
            row.setValue(replacement.reference.revision.rawValue.uuidString, forKey: "revision")
            row.setValue(try TaskSnapshotCoding.encode(replacement), forKey: "payload")
        }
    }

    public func applyOccurrence(_ reference: OccurrenceRef, command: OccurrenceCommand,
                                context edit: OccurrenceEditContext, fact: OccurrenceFactInput) throws -> OccurrenceMutation {
        try validate(reference.task)
        return try operation(write: true) { context in
            guard let row = try occurrenceRecord(reference, context: context) else { throw TaskPersistenceError.missingObject }
            let current = try occurrence(row, reference: reference, context: context)
            guard current.revision == edit.expectedRevision else { throw TaskPersistenceError.staleRevision }
            let result = try current.applying(command, context: edit, fact: fact)
            if case .changed(let value) = result {
                row.setValue(value.revision.rawValue.uuidString, forKey: "revision")
                row.setValue(try TaskSnapshotCoding.encode(value), forKey: "payload")
            }
            return result
        }
    }
}

import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func validatePrimitiveTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        try validate(definition.reference.object)
        try validate(occurrence.reference.task)
        guard occurrence.reference.task == definition.reference.object, occurrence.definitionRevision == definition.reference,
              occurrence.allowsSkipping == definition.allowsSkipping, occurrence.state == .pending, occurrence.facts.isEmpty,
              definition.availability == .active else { throw TaskPersistenceError.invalidOccurrence }
        _ = try TaskOccurrence(restoring: occurrence.snapshot)
    }
    func insertPrimitiveTask(_ definition: TaskDefinition, occurrence: TaskOccurrence, in db: Database) throws {
                try db.execute(sql: "INSERT INTO objects(library, object, kind) VALUES (?, ?, 'task')",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString])
                try db.execute(sql: "INSERT INTO tasks(library, object, revision, payload) VALUES (?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString,
                                definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(definition)])
                try db.execute(sql: "INSERT INTO occurrences(library, task, occurrence, revision, payload) VALUES (?, ?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, occurrence.reference.task.object.rawValue.uuidString,
                                occurrence.reference.occurrence.rawValue.uuidString, occurrence.revision.rawValue.uuidString,
                                TaskSnapshotCoding.encode(occurrence)])
    }
    func insertPrimitiveDocument(_ document: ContentDocument, in db: Database) throws {
                let owner = document.owner
                try validateDocumentOwner(owner, in: db)
                try db.execute(sql: """
                    INSERT INTO documents(library, object, kind, object_kind, task, revision, payload) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [scope.library.rawValue.uuidString, owner.object.object.rawValue.uuidString, documentKind(owner),
                        owner.kind == .record ? "record" : "task", owner.kind == .record ? nil : owner.object.object.rawValue.uuidString,
                        document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(document)])
    }
}

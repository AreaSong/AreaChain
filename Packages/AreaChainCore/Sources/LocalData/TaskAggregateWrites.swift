import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func writeAggregate(_ snapshot: TaskAggregateSnapshot, replacing baseline: TaskAggregateSnapshot?, in db: Database) throws {
        if let baseline {
            try updateAggregate(snapshot, baseline: baseline, in: db)
        } else {
            try insertTaskDefinition(snapshot.definition, in: db)
            try insertTaskOccurrence(snapshot.occurrence, in: db)
            try insertTaskDocument(snapshot.document, in: db)
        }
    }

    func insertTaskDefinition(_ definition: TaskDefinition, in db: Database) throws {
        let task = definition.reference.object
        try db.execute(sql: "INSERT INTO objects(library, object, kind) VALUES (?, ?, 'task')",
            arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString])
        try db.execute(sql: "INSERT INTO tasks(library, object, revision, payload) VALUES (?, ?, ?, ?)",
            arguments: definitionArguments(definition))
        try reserveDefinition(definition, in: db)
    }

    func insertTaskOccurrence(_ occurrence: TaskOccurrence, in db: Database) throws {
        let task = occurrence.reference.task
        try db.execute(sql: "INSERT INTO occurrences(library, task, occurrence, revision, payload) VALUES (?, ?, ?, ?, ?)",
            arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString, occurrence.reference.occurrence.rawValue.uuidString,
                        occurrence.revision.rawValue.uuidString, TaskSnapshotCoding.encode(occurrence)])
        try OccurrenceRevisionHistory.reserve(occurrence, in: db)
    }

    func insertTaskDocument(_ document: ContentDocument, in db: Database) throws {
        try validateNewRecordReferences(from: nil, to: document, in: db)
        let task = document.owner.object
        try db.execute(sql: """
            INSERT INTO documents(library, object, kind, object_kind, task, revision, payload)
            VALUES (?, ?, 'taskDescription', 'task', ?, ?, ?)
            """, arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString, task.object.rawValue.uuidString,
                              document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(document)])
        try reserveDocument(document, in: db)
    }

    private func updateAggregate(_ snapshot: TaskAggregateSnapshot, baseline: TaskAggregateSnapshot, in db: Database) throws {
        try updateTaskDefinitionContent(.init(snapshot), baseline: .init(baseline), in: db)
        if snapshot.occurrence.revision != baseline.occurrence.revision {
            try writePrimitiveOccurrence(snapshot.occurrence, expected: baseline.occurrence.revision, in: db)
        }
    }

    func updateTaskDefinitionContent(_ snapshot: TaskDefinitionContent, baseline: TaskDefinitionContent, in db: Database) throws {
        let task = snapshot.definition.reference.object
        if snapshot.definition.reference.revision != baseline.definition.reference.revision {
            try db.execute(sql: "UPDATE tasks SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                arguments: [snapshot.definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(snapshot.definition),
                            task.library.rawValue.uuidString, task.object.rawValue.uuidString, baseline.definition.reference.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
            try reserveDefinition(snapshot.definition, in: db)
        }
        if snapshot.document.revision != baseline.document.revision {
            try validateNewRecordReferences(from: baseline.document, to: snapshot.document, in: db)
            try db.execute(sql: "UPDATE documents SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                arguments: [snapshot.document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(snapshot.document),
                            task.library.rawValue.uuidString, task.object.rawValue.uuidString, baseline.document.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
            try reserveDocument(snapshot.document, in: db)
        }
    }

    private func definitionArguments(_ definition: TaskDefinition) throws -> StatementArguments {
        [definition.reference.object.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString,
         definition.reference.revision.rawValue.uuidString, try TaskSnapshotCoding.encode(definition)]
    }

    func reserveDefinition(_ definition: TaskDefinition, in db: Database) throws {
        try ContentRevisionHistory.reserve(.definition, object: definition.reference.object,
            revision: definition.reference.revision.rawValue.uuidString, in: db)
    }

    func reserveDocument(_ document: ContentDocument, in db: Database) throws {
        try ContentRevisionHistory.reserve(.document, object: document.owner.object, revision: document.revision.rawValue.uuidString, in: db)
    }
}

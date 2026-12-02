import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func validatePrimitiveTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        try validate(definition.reference.object)
        try validate(occurrence.reference.task)
        try Self.requirePrimitiveStart(definition, occurrence: occurrence)
    }

    static func requirePrimitiveStart(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        guard occurrence.reference.task == definition.reference.object, occurrence.definitionRevision == definition.reference,
              occurrence.allowsSkipping == definition.allowsSkipping, occurrence.state == .pending, occurrence.facts.isEmpty,
              occurrence.recurrence == nil, definition.availability == .active, definition.lifecycle == nil else {
            throw TaskPersistenceError.invalidOccurrence
        }
        _ = try TaskOccurrence(restoring: occurrence.snapshot)
    }
    func insertPrimitiveTask(_ definition: TaskDefinition, occurrence: TaskOccurrence, in db: Database) throws {
                guard try !LocalRequestLedger.clipboardRecordReserves(definition.reference.object, in: db),
                      try !FileImportBatchJournal.reserves(definition.reference.object, in: db),
                      try !BookmarkOfflineRows.objectReserved(definition.reference.object, in: db) else {
                    throw TaskPersistenceError.duplicateIdentity
                }
                try db.execute(sql: "INSERT INTO objects(library, object, kind) VALUES (?, ?, 'task')",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString])
                try db.execute(sql: "INSERT INTO tasks(library, object, revision, payload) VALUES (?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString,
                                definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(definition)])
                try db.execute(sql: "INSERT INTO occurrences(library, task, occurrence, revision, payload) VALUES (?, ?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, occurrence.reference.task.object.rawValue.uuidString,
                                occurrence.reference.occurrence.rawValue.uuidString, occurrence.revision.rawValue.uuidString,
                                TaskSnapshotCoding.encode(occurrence)])
                try OccurrenceRevisionHistory.reserve(occurrence, in: db)
        try reserveDefinition(definition, in: db)
        try BusinessEffectLedger.recordPrimitive(.primitiveTask, object: definition.reference.object,
            revision: definition.reference.revision.rawValue.uuidString, occurrence: occurrence, definition: definition, in: db)
    }
    func insertPrimitiveDocument(_ document: ContentDocument, in db: Database) throws {
        try validateNewDocumentReferences(from: nil, to: document, in: db)
        let payload = try TaskSnapshotCoding.encodeCanonicalDocument(document)
                let owner = document.owner
                try validateDocumentOwner(owner, in: db)
                try db.execute(sql: """
                    INSERT INTO documents(library, object, kind, object_kind, task, revision, payload) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [scope.library.rawValue.uuidString, owner.object.object.rawValue.uuidString, documentKind(owner),
                        owner.kind == .record ? "record" : "task", owner.kind == .record ? nil : owner.object.object.rawValue.uuidString,
                        document.revision.rawValue.uuidString, payload])
        try ContentRevisionHistory.reserve(document, payload: payload, in: db)
        try BusinessEffectLedger.recordPrimitive(.primitiveDocumentCreate, object: owner.object, revision: document.revision.rawValue.uuidString, in: db)
    }
    func updatePrimitiveDefinition(_ replacement: TaskDefinition, expected: ObjectRevision, in db: Database) throws {
        let reference = replacement.reference.object
                try db.execute(sql: "UPDATE tasks SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                    arguments: [replacement.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(replacement),
                                scope.library.rawValue.uuidString, reference.object.rawValue.uuidString, expected.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
        try reserveDefinition(replacement, in: db)
        try BusinessEffectLedger.recordPrimitive(.primitiveDefinition, object: reference,
            revision: replacement.reference.revision.rawValue.uuidString, definition: replacement, in: db)
    }
    func writePrimitiveOccurrence(_ changed: TaskOccurrence, expected: ObjectRevision, standalone: Bool = false, in db: Database) throws {
        let reference = changed.reference
        try OccurrenceRevisionHistory.reserve(changed, in: db)
        try db.execute(sql: """
            UPDATE occurrences SET revision = ?, payload = ?
            WHERE library = ? AND task = ? AND occurrence = ? AND revision = ?
            """, arguments: [changed.revision.rawValue.uuidString, TaskSnapshotCoding.encode(changed),
                reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString,
                reference.occurrence.rawValue.uuidString, expected.rawValue.uuidString])
        guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
        if standalone {
            try BusinessEffectLedger.recordPrimitive(.primitiveOccurrence, object: reference.task, revision: changed.revision.rawValue.uuidString,
                occurrence: changed, in: db)
        }
    }
    func writePrimitiveDocument(_ document: ContentDocument, replacing old: ContentDocument, in db: Database) throws {
        try validateNewDocumentReferences(from: old, to: document, in: db)
        let payload = try TaskSnapshotCoding.encodeCanonicalDocument(document)
                try db.execute(sql: "UPDATE documents SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                    arguments: [document.revision.rawValue.uuidString, payload,
                        scope.library.rawValue.uuidString, document.owner.object.object.rawValue.uuidString, old.revision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
        try ContentRevisionHistory.reserve(document, payload: payload, in: db)
        try BusinessEffectLedger.recordPrimitive(.primitiveDocumentEdit, object: document.owner.object,
            revision: document.revision.rawValue.uuidString, in: db)
    }
    static func primitiveConnectionSettings(_ db: Database) throws -> TemporaryConnectionSettings {
                guard let busy = try Int.fetchOne(db, sql: "PRAGMA busy_timeout"),
                      let journal = try String.fetchOne(db, sql: "PRAGMA journal_mode"),
                      let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous"),
                      let foreignKeys = try Int.fetchOne(db, sql: "PRAGMA foreign_keys") else { throw TaskPersistenceError.unavailable }
                return .init(busyMilliseconds: busy, journal: journal, synchronous: synchronous, foreignKeys: foreignKeys == 1)
    }
}

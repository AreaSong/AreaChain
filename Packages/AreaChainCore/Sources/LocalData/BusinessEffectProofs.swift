import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

enum BusinessEffectEvidence {
    case collection(CollectionRequestRecord)
    case task(TaskRequestRecord)
    case taskGroup(TaskGroupRequestRecord)
    case taskGroupHistory(TaskGroupHistoryRequestRecord)
    case taskParent(TaskParentRequestRecord)
    case taskParentHistory(TaskParentHistoryRequestRecord)
    case taskDefinition(TaskDefinitionRequestRecord)
    case taskLifecycle(TaskLifecycleRequestRecord)
    case recurringDefinition(TaskDefinitionContent)
    case record(RecordRequestRecord)
    case tag(TagRequestRecord)
}

struct BusinessEffectProofs {
    private struct Source {
        let kind: BusinessEffectKind
        let commit: CommitID
        var requestOrdinal: Int64?
        var version: ContentVersionRef?
        var groupHistory = false
        var parentHistory = false
    }

    private var entries: [CommitRequestRef: Source] = [:]
    var isEmpty: Bool { entries.isEmpty }

    static func read(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws -> Self {
        var result = Self()
        let rows = try Row.fetchCursor(db, sql: "SELECT rowid AS sequence, * FROM requests WHERE commit_id IS NOT NULL ORDER BY rowid")
        while let row = try rows.next() {
            try cancellation?.check()
            let request = try reference(row, scope: scope)
            let kind = row["kind"] as String
            let category: BusinessEffectKind
            if kind == "ocr" {
                guard try BusinessEffectLedger.isUserRevision(OCRSnapshotCoding.request(from: row["input"]).mutation) else { continue }
                category = .ocrRevision
            } else if kind == LocalRequestKind.ocrTaskDescription.rawValue {
                category = .taskDefinitionEdit
            } else if kind == LocalRequestKind.taskGroupHistory.rawValue {
                category = .taskGroup
            } else if kind == LocalRequestKind.taskParentHistory.rawValue {
                category = .taskParent
            } else {
                guard let known = BusinessEffectKind(rawValue: kind) else { throw TaskPersistenceError.corruptRecord }
                category = known
            }
            if category == .resource, try BookmarkOfflineRows.assetReserved(request, in: db) { continue }
            result.entries[request] = try .init(kind: category, commit: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["commit_id"])),
                requestOrdinal: row["sequence"], groupHistory: kind == LocalRequestKind.taskGroupHistory.rawValue,
                parentHistory: kind == LocalRequestKind.taskParentHistory.rawValue)
        }
        let archived = try Row.fetchCursor(db, sql: "SELECT * FROM bookmark_offline_jobs WHERE commit_id IS NOT NULL")
        while let row = try archived.next() {
            try cancellation?.check()
            let job = try BookmarkOfflineRows(row, scope: scope)
            guard result.entries[job.intent.request] == nil, let commit = job.commit else { throw TaskPersistenceError.corruptRecord }
            result.entries[job.intent.request] = .init(kind: .bookmarkOffline, commit: commit, version: job.intent.version)
        }
        return result
    }

    mutating func consume(_ fact: BusinessEffectRecord, after lastRequest: inout Int64, in db: Database, scope: LibraryScope,
                          validatedRequests: ValidatedEffectRequests?) throws -> BusinessEffectEvidence? {
        guard let request = fact.request else {
            try validatePrimitive(fact, in: db)
            return nil
        }
        guard let source = entries.removeValue(forKey: request), fact.commit == source.commit else { throw TaskPersistenceError.corruptRecord }
        if let ordinal = source.requestOrdinal {
            guard ordinal > lastRequest else { throw TaskPersistenceError.corruptRecord }
            lastRequest = ordinal
        }
        if source.kind == .taskParent {
            return try readTaskParent(fact, request: request, history: source.parentHistory, in: db, scope: scope)
        }
        guard fact.parentControl == nil else { throw TaskPersistenceError.corruptRecord }
        if source.kind == .taskGroup {
            return try readTaskGroup(fact, request: request, isHistory: source.groupHistory, in: db, scope: scope)
        }
        guard fact.groupControl == nil else { throw TaskPersistenceError.corruptRecord }
        if source.kind == .collection {
            return try readCollection(fact, request: request, in: db, scope: scope)
        }
        if source.kind == .task {
            let record = try validatedRequests?.task(request, rowID: source.requestOrdinal) ??
                TaskRequestRecord.read(request, in: db, scope: scope)
            guard let row = record, row.commitID == fact.commit else {
                throw TaskPersistenceError.corruptRecord
            }
            if case .priorityHistory = row.request.mutation {
                guard case .taskPriority? = fact.command?.candidate.current, fact.occurrence == nil else {
                    throw TaskPersistenceError.corruptRecord
                }
            } else if row.request.mutation.isHistoryEdit {
                guard fact.command != nil, fact.occurrence == row.output.occurrence.reference else { throw TaskPersistenceError.corruptRecord }
            } else {
                try Self.validateOrdinaryTaskEffect(fact, record: row)
            }
            return .task(row)
        }
        if source.kind == .record {
            let record = try validatedRequests?.record(request, rowID: source.requestOrdinal) ??
                RecordRequestRecord.read(request, in: db, scope: scope)
            guard let row = record, row.commitID == fact.commit,
                  fact.occurrence == nil else { throw TaskPersistenceError.corruptRecord }
            if row.request.mutation.isHistoryEdit {
                guard case .recordContent? = fact.command?.candidate.current else { throw TaskPersistenceError.corruptRecord }
            } else {
                try Self.validateRecordEffect(fact, record: row)
            }
            return .record(row)
        }
        if source.kind == .resource {
            let record = try validatedRequests?.resource(request, rowID: source.requestOrdinal) ??
                ResourceRequestRecord.read(request, in: db, scope: scope)
            guard let record, record.commitID == fact.commit else { throw TaskPersistenceError.corruptRecord }
            try Self.prove(fact, lifecycle: LifecycleEffect.resource(record.request.mutation), ordinary: BusinessEffectLedger.resourceKind(record))
            return nil
        }
        if [.bookmark, .tag].contains(source.kind) {
            return try readLifecycleObject(fact, kind: source.kind, request: request, in: db, scope: scope)
        }
        if source.kind == .taskLifecycle { return try readLifecycle(fact, request: request, in: db, scope: scope) }
        if source.kind == .taskDefinitionEdit {
            return try .taskDefinition(readDefinition(fact, request: request, in: db, scope: scope))
        }
        guard fact.kind == source.kind, fact.command == nil, fact.object == source.version?.object, fact.occurrence == nil,
              fact.revision == source.version?.contentRevision.rawValue else { throw TaskPersistenceError.corruptRecord }
        return try readDefinitionSources(fact, request: request, in: db, scope: scope)
    }

    private func readTaskParent(_ fact: BusinessEffectRecord, request: CommitRequestRef, history: Bool,
                                in db: Database, scope: LibraryScope) throws -> BusinessEffectEvidence {
        if history {
            guard let record = try TaskParentHistoryRequestRecord.read(request, in: db, scope: scope) else {
                throw TaskPersistenceError.corruptRecord
            }
            try fact.requireTaskParentControl(record)
            return .taskParentHistory(record)
        }
        guard fact.kind == .taskParent, fact.command == nil, fact.groupControl == nil, fact.parentControl == nil,
              fact.object == nil, fact.occurrence == nil, fact.revision == nil,
              let record = try TaskParentRequestRecord.read(request, in: db, scope: scope), record.commit == fact.commit else {
            throw TaskPersistenceError.corruptRecord
        }
        return .taskParent(record)
    }

    private func readCollection(_ fact: BusinessEffectRecord, request: CommitRequestRef, in db: Database, scope: LibraryScope)
        throws -> BusinessEffectEvidence {
        let kinds: [BusinessEffectKind] = [.collection, .collectionRename, .collectionQueryEdit, .collectionRecycle, .collectionRestore, .undo, .redo]
        guard kinds.contains(fact.kind), let row = try CollectionRequestRecord.read(request, in: db, scope: scope),
              row.commit == fact.commit, fact.occurrence == nil else { throw TaskPersistenceError.corruptRecord }
        if fact.command == nil {
            try Self.prove(fact, lifecycle: LifecycleEffect.collection(row.request.mutation),
                ordinary: BusinessHistoryProjection.collectionKind(row))
        }
        return .collection(row)
    }

    private func readTaskGroup(_ fact: BusinessEffectRecord, request: CommitRequestRef, isHistory: Bool,
                               in db: Database, scope: LibraryScope) throws -> BusinessEffectEvidence {
        if isHistory {
            guard let row = try TaskGroupHistoryRequestRecord.read(request, in: db, scope: scope) else {
                throw TaskPersistenceError.corruptRecord
            }
            try fact.requireTaskGroupControl(row)
            return .taskGroupHistory(row)
        }
        guard let row = try TaskGroupRequestRecord.read(request, in: db, scope: scope), row.commit == fact.commit,
              fact.kind == .taskGroup, fact.object == row.output.root.task, fact.occurrence == nil, fact.revision == nil,
              fact.command == nil, fact.groupControl == nil, fact.id > 0, row.observedHead == fact.id - 1 else {
            throw TaskPersistenceError.corruptRecord
        }
        return .taskGroup(row)
    }

    private func readLifecycleObject(_ fact: BusinessEffectRecord, kind: BusinessEffectKind, request: CommitRequestRef,
                                     in db: Database, scope: LibraryScope) throws -> BusinessEffectEvidence? {
        switch kind {
        case .bookmark:
            guard let row = try BookmarkRequestRecord.read(request, in: db, scope: scope), row.commitID == fact.commit else {
                throw TaskPersistenceError.corruptRecord
            }
            try Self.prove(fact, lifecycle: LifecycleEffect.bookmark(row.request.mutation), ordinary: .bookmark)
            return nil
        case .tag:
            guard let row = try TagRequestRecord.read(request, in: db, scope: scope), row.commit == fact.commit else {
                throw TaskPersistenceError.corruptRecord
            }
            try Self.prove(fact, lifecycle: LifecycleEffect.tag(row.request.mutation), ordinary: .tag)
            return .tag(row)
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    static func validateRecordEffect(_ fact: BusinessEffectRecord, record: RecordRequestRecord) throws {
        guard fact.request == record.request.reference, fact.commit == record.commitID else { throw TaskPersistenceError.corruptRecord }
        try prove(fact, lifecycle: LifecycleEffect.record(record.request.mutation), ordinary: BusinessEffectLedger.recordKind(record))
    }

    static func validateOrdinaryTaskEffect(_ fact: BusinessEffectRecord, record: TaskRequestRecord) throws {
        guard fact.request == record.request.reference, fact.commit == record.commitID,
              fact.kind == BusinessEffectLedger.taskKind(record), fact.command == nil, fact.object == nil,
              fact.occurrence == nil, fact.revision == nil else { throw TaskPersistenceError.corruptRecord }
    }

    private static func prove(_ fact: BusinessEffectRecord, lifecycle: @autoclosure () throws -> LifecycleEffect?,
                       ordinary: BusinessEffectKind) throws {
        let expected: LifecycleEffect?
        do { expected = try lifecycle() } catch { throw TaskPersistenceError.corruptRecord }
        guard fact.command == nil, fact.occurrence == nil else { throw TaskPersistenceError.corruptRecord }
        if let expected {
            guard expected.matches(fact) else { throw TaskPersistenceError.corruptRecord }
        } else {
            guard fact.kind == ordinary, fact.object == nil, fact.revision == nil, fact.lifecycleTime == nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    private func readLifecycle(_ fact: BusinessEffectRecord, request: CommitRequestRef, in db: Database, scope: LibraryScope)
        throws -> BusinessEffectEvidence {
        guard let record = try TaskLifecycleRequestRecord.read(request, in: db, scope: scope),
              fact.kind == record.kind, fact.commit == record.commit, fact.command == nil, fact.occurrence == nil,
              fact.object == record.request.expected.object, fact.revision == record.request.revision.rawValue,
              fact.lifecycleTime == record.request.effectiveAt else {
            throw TaskPersistenceError.corruptRecord
        }
        return .taskLifecycle(record)
    }

    private func readDefinitionSources(_ fact: BusinessEffectRecord, request: CommitRequestRef, in db: Database, scope: LibraryScope)
        throws -> BusinessEffectEvidence? {
        if fact.kind == .taskRecurrence {
            guard let row = try TaskRecurrenceRows.request(request, in: db) else { throw TaskPersistenceError.corruptRecord }
            let created = try TaskRecurrenceRows.creation(row, in: db, scope: scope)
            return try .recurringDefinition(.init(definition: created.output.definition, document: created.output.document))
        }
        return nil
    }

    private func readDefinition(_ fact: BusinessEffectRecord, request: CommitRequestRef, in db: Database, scope: LibraryScope) throws
        -> TaskDefinitionRequestRecord {
        guard let record = try TaskDefinitionRequestRecord.read(request, in: db, scope: scope), record.commit == fact.commit,
              fact.occurrence == nil else { throw TaskPersistenceError.corruptRecord }
        if record.request.edit.restoring != nil {
            guard case .taskDefinition? = fact.command?.candidate.current else { throw TaskPersistenceError.corruptRecord }
        } else {
            guard fact.kind == .taskDefinitionEdit, fact.command == nil, fact.object == nil, fact.revision == nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        return record
    }

    private func validatePrimitive(_ fact: BusinessEffectRecord, in db: Database) throws {
        if let occurrence = fact.primitiveOccurrence { try OccurrenceRevisionHistory.requireRecorded(occurrence, in: db) }
        let supported: [BusinessEffectKind] = [.primitiveTask, .primitiveDefinition, .primitiveOccurrence, .primitiveDocumentCreate, .primitiveDocumentEdit]
        guard supported.contains(fact.kind), let object = fact.object, let revision = fact.revision,
              fact.commit == nil, fact.command == nil else { throw TaskPersistenceError.corruptRecord }
        try CollectionStoreValidation.validateHistoryRoot(object, kind: "task", in: db)
        if fact.kind == .primitiveOccurrence {
            guard let occurrence = fact.occurrence, try Row.fetchOne(db, sql: """
                SELECT 1 FROM occurrence_revisions WHERE library=? AND task=? AND occurrence=? AND revision=?
                """, arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString,
                occurrence.occurrence.rawValue.uuidString, revision.uuidString]) != nil else {
                throw TaskPersistenceError.corruptRecord
            }
        } else {
            guard fact.occurrence == nil else { throw TaskPersistenceError.corruptRecord }
            let field: ContentRevisionHistory.Kind = fact.kind == .primitiveDocumentCreate || fact.kind == .primitiveDocumentEdit
                ? .document : .definition
            try ContentRevisionHistory.require(field, object: object, revision: revision.uuidString, in: db)
        }
    }

    private static func reference(_ row: Row, scope: LibraryScope) throws -> CommitRequestRef {
        guard row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        return try .init(library: scope.library, invocation: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["invocation"])),
            request: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["request"])))
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum BusinessEffectLedger {
    static let schema = """
        CREATE TABLE business_effects (
            ordinal INTEGER PRIMARY KEY, library TEXT NOT NULL, kind TEXT NOT NULL, invocation TEXT, request TEXT, commit_id TEXT,
            object TEXT, occurrence TEXT, revision TEXT, expected_head INTEGER, source INTEGER, expected_revision TEXT, occurred REAL,
            expected_occurrence_revision TEXT, expected_content TEXT, content_revision TEXT,
            target_kind TEXT CHECK(target_kind IS NULL OR target_kind IN ('taskPriority','taskReminders','taskSchedule','taskDefinition')),
            UNIQUE(library,invocation,request), UNIQUE(library,commit_id), UNIQUE(library,object,occurrence,ordinal),
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """

    static let taskLifecycleIndex = """
        CREATE INDEX task_lifecycle_boundaries ON business_effects(library,object,occurred,ordinal)
        WHERE kind IN ('taskRecycle','taskRestore')
        """

    static func recordRequest(_ ref: CommitRequestRef, kind: BusinessEffectKind, commit: CommitID?,
                              lifecycle: LifecycleEffect? = nil, in db: Database) throws {
        guard let commit else { return }
        if let lifecycle {
            try recordLifecycle(ref, commit: commit, lifecycle, in: db)
            return
        }
        if kind == .resource, try BookmarkOfflineRows.assetReserved(ref, in: db) { return }
        try insert(kind: kind, library: ref.library, request: ref, commit: commit, in: db)
    }

    static func recordCollection(_ record: CollectionRequestRecord, command: BusinessHistoryCommand?, in db: Database) throws {
        let lifecycle = try LifecycleEffect.collection(record.request.mutation)
        guard let commit = record.commit else {
            guard command == nil else { throw TaskPersistenceError.corruptRecord }
            return
        }
        let ref = record.request.reference
        if let command {
            try recordControl(command, request: ref, commit: commit, in: db)
        } else {
            let kind: BusinessEffectKind = BusinessHistoryProjection.isRename(record) ? .collectionRename : .collection
            try recordRequest(ref, kind: kind, commit: commit, lifecycle: lifecycle, in: db)
        }
    }

    static func recordTask(_ record: TaskRequestRecord, command: BusinessHistoryCommand?, in db: Database) throws {
        let ref = record.request.reference
        if record.request.mutation.isHistoryEdit {
            guard let command, let commit = record.commitID else { throw TaskPersistenceError.corruptRecord }
            try recordControl(command, request: ref, commit: commit, in: db)
        } else {
            guard command == nil else { throw TaskPersistenceError.corruptRecord }
            try recordRequest(ref, kind: taskKind(record), commit: record.commitID, in: db)
        }
    }

    static func taskKind(_ record: TaskRequestRecord) -> BusinessEffectKind {
        if case .state = record.request.mutation { return .taskState }
        if case .edit = record.request.mutation { return .taskEdit }
        if case .priority = record.request.mutation { return .taskPriority }
        if case .reminders(let edit) = record.request.mutation {
            return edit.recurrenceTarget == nil ? .taskReminders : .taskDerivedReminders
        }
        if case .timing(let edit) = record.request.mutation, !edit.fixesRecurrence { return .taskSchedule }
        return .task
    }

    static func recordRecord(_ record: RecordRequestRecord, command: BusinessHistoryCommand?, in db: Database) throws {
        let ref = record.request.reference
        if record.request.mutation.isHistoryEdit {
            guard let command, let commit = record.commitID else { throw TaskPersistenceError.corruptRecord }
            try recordControl(command, request: ref, commit: commit, in: db)
        } else {
            guard command == nil else { throw TaskPersistenceError.corruptRecord }
            try recordRequest(ref, kind: recordKind(record), commit: record.commitID, lifecycle: LifecycleEffect.record(record.request.mutation), in: db)
        }
    }

    static func recordKind(_ record: RecordRequestRecord) -> BusinessEffectKind {
        if case .edit = record.request.mutation { return .recordEdit }
        if case .setRecycled(let edit) = record.request.mutation { return edit.recycled ? .recordRecycle : .recordRestore }
        return .record
    }

    static func resourceKind(_ record: ResourceRequestRecord) -> BusinessEffectKind {
        if case .setRecycled(let edit) = record.request.mutation { return edit.recycled ? .resourceRecycle : .resourceRestore }
        return .resource
    }

    static func recordTaskLifecycle(_ record: TaskLifecycleRequestRecord, in db: Database) throws {
        let target = ObjectRevisionRef(object: record.request.expected.object, revision: record.request.revision)
        let lifecycle = try LifecycleEffect(target, record.kind, record.request.effectiveAt)
        try recordLifecycle(record.request.reference, commit: record.commit, lifecycle, in: db)
    }

    private static func recordLifecycle(_ ref: CommitRequestRef, commit: CommitID, _ lifecycle: LifecycleEffect, in db: Database) throws {
        let time = lifecycle.at.value.timeIntervalSinceReferenceDate, target = lifecycle.target
        if let prior = try LifecycleEffect.lastTime(of: target.object, in: db), time < prior {
            throw LifecycleEffectFailure.clockMovedBackward
        }
        try db.execute(sql: """
            INSERT INTO business_effects(library,kind,invocation,request,commit_id,object,revision,occurred) VALUES (?,?,?,?,?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, lifecycle.kind.rawValue, ref.invocation.rawValue.uuidString,
                ref.request.rawValue.uuidString, commit.rawValue.uuidString, target.object.object.rawValue.uuidString,
                target.revision.rawValue.uuidString, time])
        try advance(db)
    }

    static func recordTaskDefinition(_ record: TaskDefinitionRequestRecord, command: BusinessHistoryCommand?, in db: Database) throws {
        let ref = record.request.reference
        if record.request.edit.restoring != nil {
            guard let command, let commit = record.commit else { throw TaskPersistenceError.corruptRecord }
            try recordControl(command, request: ref, commit: commit, in: db)
        } else {
            guard command == nil else { throw TaskPersistenceError.corruptRecord }
            try recordRequest(ref, kind: .taskDefinitionEdit, commit: record.commit, in: db)
        }
    }

    private static func recordControl(_ command: BusinessHistoryCommand, request: CommitRequestRef, commit: CommitID, in db: Database) throws {
        guard command.reference == request else { throw TaskPersistenceError.corruptRecord }
        let target = command.candidate.current
        let occurrence: OccurrenceRevisionRef?
        let targetKind: String?
        switch target {
        case .occurrence(let ref), .taskDescription(let ref, _): occurrence = ref; targetKind = nil
        case .recordContent, .collection: occurrence = nil; targetKind = nil
        case .taskDefinition: occurrence = nil; targetKind = "taskDefinition"
        case .taskPriority: occurrence = nil; targetKind = "taskPriority"
        case .taskReminders(let ref): occurrence = ref; targetKind = "taskReminders"
        case .taskSchedule(let ref): occurrence = ref; targetKind = "taskSchedule"
        }
        guard (target.document != nil) == (command.newContentRevision != nil) else { throw TaskPersistenceError.corruptRecord }
        try db.execute(sql: """
            INSERT INTO business_effects(library,kind,invocation,request,commit_id,object,occurrence,revision,expected_head,source,expected_revision,
                occurred,expected_occurrence_revision,expected_content,content_revision,target_kind)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, arguments: [request.library.rawValue.uuidString, command.direction.rawValue, request.invocation.rawValue.uuidString,
                request.request.rawValue.uuidString, commit.rawValue.uuidString, target.object.object.rawValue.uuidString,
                occurrence?.occurrence.occurrence.rawValue.uuidString,
                command.newRevision.rawValue.uuidString, command.candidate.head, command.candidate.source,
                target.revision.rawValue.uuidString, command.time.value.timeIntervalSinceReferenceDate,
                target.document == nil ? nil : occurrence?.revision.rawValue.uuidString,
                target.document?.content.contentRevision.rawValue.uuidString, command.newContentRevision?.rawValue.uuidString, targetKind])
        try advance(db)
    }

    static func recordPrimitive(_ kind: BusinessEffectKind, object: ObjectRef, revision: String,
                                occurrence: OccurrenceID? = nil, in db: Database) throws {
        try insert(kind: kind, library: object.library, object: object, occurrence: occurrence, revision: revision, in: db)
    }

    static func recordOffline(_ version: ContentVersionRef, request: CommitRequestRef, commit: CommitID, in db: Database) throws {
        try insert(kind: .bookmarkOffline, library: request.library, request: request, commit: commit, object: version.object,
            revision: version.contentRevision.rawValue.uuidString, in: db)
    }

    private static func insert(kind: BusinessEffectKind, library: LibraryID, request: CommitRequestRef? = nil,
                               commit: CommitID? = nil, object: ObjectRef? = nil, occurrence: OccurrenceID? = nil,
                               revision: String? = nil, in db: Database) throws {
        try db.execute(sql: "INSERT INTO business_effects(library,kind,invocation,request,commit_id,object,occurrence,revision) VALUES (?,?,?,?,?,?,?,?)",
            arguments: [library.rawValue.uuidString, kind.rawValue, request?.invocation.rawValue.uuidString, request?.request.rawValue.uuidString,
                commit?.rawValue.uuidString, object?.object.rawValue.uuidString, occurrence?.rawValue.uuidString, revision])
        try advance(db)
    }

    private static func advance(_ db: Database) throws {
        try db.execute(sql: "UPDATE store_scope SET business_head=? WHERE business_head+1=?",
            arguments: [db.lastInsertedRowID, db.lastInsertedRowID])
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> BusinessEffectRecord? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM business_effects WHERE library=? AND invocation=? AND request=?",
            arguments: BookmarkOfflineRows.key(reference))
        return try row.map { try BusinessEffectRecord($0, scope: scope) }
    }

    static func isUserRevision(_ mutation: LocalOCRMutation) -> Bool {
        if case .edit(let value) = mutation, case .revisePage = value.edit { return true }
        return false
    }

    static func project(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws -> BusinessHistoryProjection {
        try project(db, scope: scope, cancellation: cancellation, validatedRequests: nil)
    }

    static func validateRequestsAndEffects(_ db: Database, scope: LibraryScope,
                                          cancellation: ContentSearchCancellation?) throws -> BusinessHistoryProjection {
        let requests = try LocalRequestLedger.validateAll(db, scope: scope, cancellation: cancellation)
        let tags = try TagJournalProjection.read(db, scope: scope, cancellation: cancellation)
        try tags.verifyHeads(db, scope: scope, cancellation: cancellation)
        try TaskCaptureRows.validate(db, scope: scope, cancellation: cancellation)
        try TaskRecurrenceRows.validate(db, scope: scope, cancellation: cancellation)
        return try project(db, scope: scope, cancellation: cancellation, validatedRequests: requests)
    }

    private static func project(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?,
                                validatedRequests: ValidatedEffectRequests?) throws -> BusinessHistoryProjection {
        var expected = try BusinessEffectProofs.read(db, scope: scope, cancellation: cancellation)
        var projection = BusinessHistoryProjection(), lastRequest: Int64 = 0
        var lifecycle = LifecycleEffectAudit()
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM business_effects ORDER BY ordinal")
        while let row = try cursor.next() {
            try cancellation?.check()
            let fact = try BusinessEffectRecord(row, scope: scope)
            let evidence = try expected.consume(fact, after: &lastRequest, in: db, scope: scope, validatedRequests: validatedRequests)
            try lifecycle.observe(fact)
            try projection.append(fact, evidence: evidence)
        }
        guard expected.isEmpty, try Int.fetchOne(db, sql: "SELECT business_head FROM store_scope") == projection.count else {
            throw TaskPersistenceError.corruptRecord
        }
        try lifecycle.validateTombstones(in: db, scope: scope, cancellation: cancellation)
        try projection.validateCollectionHeads(db, scope: scope, cancellation: cancellation)
        try projection.validateOccurrences(db, scope: scope, cancellation: cancellation)
        return projection
    }
}

import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding
import Foundation

enum LocalRequestKind: String {
    case task, record, resource, ocr, collection, taskParent, bookmark, bookmarkOffline, collectionParent, pipelineTask, tag
    case taskCapture, captureChild, taskRecurrence, taskRecurrenceChange, taskDefinitionEdit
    case ocrTaskDescription, taskLifecycle, taskGroup, taskGroupHistory
}

/// 仅同一次关系审计的事实投影使用。只保留已完成关系验证的值，不保留游标行。
struct ValidatedEffectRequests {
    fileprivate enum Request {
        case task(TaskRequestRecord)
        case record(RecordRequestRecord)
        case resource(ResourceRequestRecord)
    }

    fileprivate struct Entry {
        let rowID: Int64
        let request: Request
    }

    fileprivate let entries: [CommitRequestRef: Entry]

    func task(_ reference: CommitRequestRef, rowID: Int64?) throws -> TaskRequestRecord {
        guard let entry = entries[reference], entry.rowID == rowID, case .task(let record) = entry.request else {
            throw TaskPersistenceError.corruptRecord
        }
        return record
    }

    func record(_ reference: CommitRequestRef, rowID: Int64?) throws -> RecordRequestRecord {
        guard let entry = entries[reference], entry.rowID == rowID, case .record(let record) = entry.request else {
            throw TaskPersistenceError.corruptRecord
        }
        return record
    }

    func resource(_ reference: CommitRequestRef, rowID: Int64?) throws -> ResourceRequestRecord {
        guard let entry = entries[reference], entry.rowID == rowID, case .resource(let record) = entry.request else {
            throw TaskPersistenceError.corruptRecord
        }
        return record
    }
}

/// 本地业务共用身份键和结果表；这里只分派已知编码，不提供任意事务或运行时框架。
enum LocalRequestLedger {
    static func clipboardRecordReserves(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: """
            SELECT 1 FROM clipboard_records WHERE library=? AND object=? UNION ALL
            SELECT 1 FROM clipboard_conversions WHERE library=? AND object=?
            """, arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString,
                object.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil
    }
    static func importReservesObject(_ object: ObjectRef, in db: Database) throws -> Bool {
        try clipboardRecordReserves(object, in: db) || FileImportBatchJournal.reserves(object, in: db) ||
            Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND object=?", arguments:
                [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil
    }

    static func preparedTargetReservesObject(_ object: ObjectRef, in db: Database) throws -> Bool {
        try importReservesObject(object, in: db) || BookmarkOfflineRows.objectReserved(object, in: db)
    }
    static func kind(_ reference: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
        if let kind = try TaskCaptureRows.kind(reference, in: db) { return kind }
        if try PipelineRunRecord.isReserved(reference, in: db) { return .pipelineTask }
        if try OCRTaskDescriptionClaim.read(reference, in: db) != nil { return .ocrTaskDescription }
        if let recorded = try recordedKind(reference, in: db) { return recorded }
        if let pending = try preparedKind(reference, in: db) { return pending }
        if try BookmarkOfflineRows.jobReserved(reference, in: db) { return .bookmarkOffline }
        if try BookmarkOfflineRows.assetReserved(reference, in: db) { return .resource }
        return nil
    }
    static func reservedBeforeCapture(_ reference: CommitRequestRef, in db: Database) throws -> Bool {
        try OCRTaskDescriptionClaim.read(reference, in: db) != nil || hasOtherPreparedReservation(reference, in: db)
    }
    static func hasOtherPreparedReservation(_ reference: CommitRequestRef, in db: Database) throws -> Bool {
        try PipelineRunRecord.isReserved(reference, in: db) || hasPreparedOrigin(reference, in: db) ||
            BookmarkOfflineRows.jobReserved(reference, in: db) || BookmarkOfflineRows.assetReserved(reference, in: db)
    }
    static func hasPreparedOrigin(_ reference: CommitRequestRef, in db: Database) throws -> Bool {
        try preparedKind(reference, in: db) != nil
    }
    private static func preparedKind(_ reference: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
        if try Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) != nil {
            return .resource
        }
        if try Row.fetchOne(db, sql: "SELECT 1 FROM clipboard_records WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) != nil {
            return .record
        }
        if try ClipboardRichJournal.read(reference, in: db, scope: .init(library: reference.library)) != nil { return .record }
        if try FileImportBatchJournal.member(reference, in: db, scope: .init(library: reference.library)) != nil { return .resource }
        if try FileImportCollectionReservation.contains(reference, in: db) { return .collection }
        return nil
    }
    static func acceptsRecord(_ request: LocalRecordRequest, in db: Database) throws -> Bool {
        if let kind = try kind(request.reference, in: db), kind != .record { return false }
        if case .setRecycled = request.mutation,
           try !OCRStoreValidation.allowsCapture([request.reference], creating: [], in: db, scope: .init(library: request.reference.library)) {
            return false
        }
        if case .create(let value) = request.mutation,
           try FileImportBatchJournal.reserves(value.metadata.reference.object, in: db) { return false }
        let encoded = try RecordSnapshotCoding.encode(request)
        if let rich = try ClipboardRichJournal.read(request.reference, in: db, scope: .init(library: request.reference.library)) {
            guard rich.accepted != nil, try RecordSnapshotCoding.encode(rich.proposal.request) == encoded else { return false }
        }
        if case .create(let value) = request.mutation,
           let raw = try Row.fetchOne(db, sql: "SELECT * FROM clipboard_conversions WHERE library=? AND object=?",
               arguments: [request.reference.library.rawValue.uuidString, value.metadata.reference.object.object.rawValue.uuidString]) {
            let rich = try ClipboardRichJournal(row: raw, scope: .init(library: request.reference.library))
            guard rich.accepted != nil, try RecordSnapshotCoding.encode(rich.proposal.request) == encoded else { return false }
        }
        if let binding = try ClipboardRecordJournal.read(request.reference, in: db, scope: .init(library: request.reference.library)),
           try RecordSnapshotCoding.encode(binding.input.request) != encoded { return false }
        if case .create(let value) = request.mutation,
           let row = try Row.fetchOne(db, sql: "SELECT * FROM clipboard_records WHERE library=? AND object=?",
                arguments: [request.reference.library.rawValue.uuidString, value.metadata.reference.object.object.rawValue.uuidString]) {
            let reserved = try ClipboardRecordJournal(row: row, scope: .init(library: request.reference.library))
            return try RecordSnapshotCoding.encode(reserved.input.request) == encoded
        }
        return true
    }
    static func acceptsResource(_ request: LocalResourceRequest, in db: Database) throws -> Bool {
        if let kind = try kind(request.reference, in: db), kind != .resource { return false }
        guard try FileImportReservations.allowsResource(request, in: db, scope: .init(library: request.reference.library)) else { return false }
        if try BookmarkOfflineRows.assetReserved(request.reference, in: db), try recordedKind(request.reference, in: db) == nil { return false }
        if case .create = request.mutation, try BookmarkOfflineRows.objectReserved(request.mutation.target, in: db),
           try recordedKind(request.reference, in: db) == nil { return false }
        let encoded = try ResourceSnapshotCoding.encode(request)
        if let row = try Row.fetchOne(db, sql: "SELECT payload FROM resource_outputs WHERE library=? AND invocation=? AND request=?",
            arguments: [request.reference.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString,
                request.reference.request.rawValue.uuidString]), row["payload"] as Data != encoded { return false }
        guard let content = request.mutation.proposedContent else { return true }
        let output = content.reference
        let arguments: StatementArguments = [output.object.library.rawValue.uuidString, output.object.object.rawValue.uuidString,
            output.contentRevision.rawValue.uuidString]
        // 已登记的不可变版本仍由ResourceStoreWrites核descriptor；元数据编辑不重新占用其生产者身份。
        if try Row.fetchOne(db, sql: "SELECT 1 FROM resource_versions WHERE library=? AND object=? AND revision=?", arguments: arguments) != nil { return true }
        if let row = try Row.fetchOne(db, sql: "SELECT payload FROM resource_outputs WHERE library=? AND object=? AND version=?", arguments: arguments) {
            return row["payload"] as Data == encoded
        }
        return true
    }
    static func recordedKind(_ reference: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
        guard let text = try String.fetchOne(db, sql: "SELECT kind FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) else {
            return nil
        }
        guard let value = LocalRequestKind(rawValue: text) else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func validateTaskHistory(_ record: TaskRequestRecord, lifecycle: TaskLifecycleReplay, in db: Database) throws {
        try OccurrenceRevisionHistory.requireRecorded(record.output.occurrence, in: db)
        try ContentRevisionHistory.require(.definition, metadata: record.output.definition.reference, document: record.output.document, in: db)
        if let baseline = record.baseline {
            try lifecycle.require(baseline.definition.reference.object, witness: baseline.definition.lifecycle?.revision)
            try OccurrenceRevisionHistory.requireRecorded(baseline.occurrence, in: db)
            try ContentRevisionHistory.require(.definition, metadata: baseline.definition.reference, document: baseline.document, in: db)
        }
        try CollectionStoreValidation.validateHistoryRoot(record.output.definition.reference.object, kind: "task", in: db)
    }

    private static func validateDistinctPreparedObjects(_ db: Database) throws {
        guard try Row.fetchOne(db, sql: """
            SELECT 1 FROM clipboard_records p JOIN resource_outputs r ON p.library=r.library AND p.object=r.object
            UNION ALL SELECT 1 FROM clipboard_conversions c JOIN resource_outputs r ON c.library=r.library AND c.object=r.object
            UNION ALL SELECT 1 FROM clipboard_conversions c JOIN clipboard_records p ON c.library=p.library AND c.object=p.object LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
    }

    private static func validateEffectRequest(_ row: Row, lifecycle: TaskLifecycleReplay, in db: Database, scope: LibraryScope)
        throws -> (CommitRequestRef, ValidatedEffectRequests.Entry)? {
        if row["kind"] as String == "resource" {
            let record = try ResourceRequestRecord(row: row, scope: scope)
            try ResourceStoreValidation.validateHistory(record, in: db, scope: scope)
            try CollectionStoreValidation.validateHistoryRoot(record.output.metadata.reference.object, kind: "resource", in: db)
            let reference = record.request.reference
            guard record.commitID != nil, try !BookmarkOfflineRows.assetReserved(reference, in: db) else { return nil }
            return (reference, .init(rowID: row["sequence"], request: .resource(record)))
        }
        if row["kind"] as String == "task" {
            let record = try TaskRequestRecord(row: row, scope: scope)
            try validateTaskHistory(record, lifecycle: lifecycle, in: db)
            guard record.commitID != nil else { return nil }
            return (record.request.reference, .init(rowID: row["sequence"], request: .task(record)))
        }
        let record = try RecordRequestRecord(row: row, scope: scope)
        try ContentRevisionHistory.require(.record, metadata: record.output.metadata.reference, document: record.output.document, in: db)
        if let baseline = record.baseline {
            try ContentRevisionHistory.require(.record, metadata: baseline.metadata.reference, document: baseline.document, in: db)
        }
        try CollectionStoreValidation.validateHistoryRoot(record.output.metadata.reference.object, kind: "record", in: db)
        guard record.commitID != nil else { return nil }
        return (record.request.reference, .init(rowID: row["sequence"], request: .record(record)))
    }

    static func validateAll(_ db: Database, scope: LibraryScope,
                            cancellation: ContentSearchCancellation?) throws -> ValidatedEffectRequests {
        try validateDistinctPreparedObjects(db)
        let cursor = try Row.fetchCursor(db, sql: "SELECT rowid AS sequence, * FROM requests ORDER BY rowid")
        var effectRequests: [CommitRequestRef: ValidatedEffectRequests.Entry] = [:]
        var committedCollectionRevisions = Set<ObjectRevisionRef>()
        var parentRequests: [TaskParentRequestRecord] = []
        var collectionParentRequests: [CollectionParentRequestRecord] = []
        var activeCollectionHeads: [ObjectRef: ObjectRevisionRef] = [:]
        var bookmarkHistory: [ObjectRef: [BookmarkStoredResult]] = [:]
        var taskLifecycles = TaskLifecycleReplay()
        var groupTopology = try TaskGroupTopologyReplay(revision: TaskParentStore.state(db, scope: scope).initial)
        while let row = try cursor.next() {
            try cancellation?.check()
            switch row["kind"] as String {
            case "taskParent":
                let record = try TaskParentRequestRecord(row: row, scope: scope)
                try taskLifecycles.require(record.request.child, witness: record.request.childLifecycle)
                if let parent = record.request.parent { try taskLifecycles.require(parent, witness: record.request.parentLifecycle) }
                else if record.request.parentLifecycle != nil { throw TaskPersistenceError.corruptRecord }
                parentRequests.append(record)
                try groupTopology.advance(record)
            case "collectionParent":
                let record = try CollectionParentRequestRecord(row, scope: scope), child = record.request.child
                guard activeCollectionHeads[child.object] == child,
                      record.request.parent.map({ activeCollectionHeads[$0.object] == $0 }) ?? true else {
                    throw TaskPersistenceError.corruptRecord
                }
                collectionParentRequests.append(record)
            case "task", "record", "resource":
                if let (reference, entry) = try validateEffectRequest(row, lifecycle: taskLifecycles, in: db, scope: scope) {
                    effectRequests[reference] = entry
                }
            case "collection":
                let record = try CollectionRequestRecord(row: row, scope: scope)
                if record.commit != nil {
                    guard committedCollectionRevisions.insert(record.output.reference).inserted else {
                        throw TaskPersistenceError.corruptRecord
                    }
                    let head = record.output.reference
                    activeCollectionHeads[head.object] = record.output.isDeleted ? nil : head
                }
                try CollectionStoreValidation.validateHistoryRoot(record.output.reference.object, kind: "collection", in: db)
                try CollectionStoreValidation.validateTargets(record.output, in: db, scope: scope)
                if let baseline = record.baseline { try CollectionStoreValidation.validateTargets(baseline, in: db, scope: scope) }
            case "bookmark":
                let result = try BookmarkRequestRecord.decode(row, scope: scope), object = result.output.reference.object
                try CollectionStoreValidation.validateHistoryRoot(object, kind: "bookmark", in: db)
                bookmarkHistory[object, default: []].append(result)
            case "ocr":
                let record = try OCRRequestRecord(row: row, scope: scope)
                try OCRStoreValidation.validateHistory(record, in: db, scope: scope)
            case "tag":
                // 由 TagJournalProjection 逐请求重建完整标签与关系的头。
                continue
            case "taskRecurrence":
                _ = try TaskRecurrenceRows.creation(row, in: db, scope: scope)
            case "taskRecurrenceChange":
                let change = try TaskRecurrenceRows.change(row, scope: scope).command
                try taskLifecycles.require(change.task, witness: change.lifecycleRevision)
            case "taskLifecycle":
                let record = try TaskLifecycleRequestRecord(row: row, scope: scope)
                try record.validateRoots(in: db)
                try taskLifecycles.advance(record)
            case "taskGroup", "taskGroupHistory":
                try groupTopology.requireRequest(row, lifecycle: taskLifecycles, in: db, scope: scope, cancellation: cancellation)
            case "taskDefinitionEdit", "ocrTaskDescription":
                let record = try TaskDefinitionRequestRecord(row, scope: scope)
                try record.validateRoots(in: db)
                try taskLifecycles.require(record.baseline.definition.reference.object, witness: record.baseline.definition.lifecycle?.revision)
                if record.commit == nil, record.request.edit.restoring != nil { throw TaskPersistenceError.corruptRecord }
            default: throw TaskPersistenceError.corruptRecord
            }
        }
        try taskLifecycles.validateCurrent(db, scope: scope, cancellation: cancellation)
        try TaskGroupHistoryMembers.validateOwners(db)
        try TaskParentHistory.validate(parentRequests, in: db, scope: scope, cancellation: cancellation)
        try CollectionParentRows.validate(collectionParentRequests, in: db, scope: scope, cancellation: cancellation)
        try BookmarkStoreRows.validateHeads(bookmarkHistory, in: db, scope: scope, cancellation: cancellation)
        try BookmarkOfflineRows.validateAll(db, scope: scope, bookmarks: bookmarkHistory, cancellation: cancellation)
        return ValidatedEffectRequests(entries: effectRequests)
    }
}

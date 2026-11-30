import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 同一受控连接的窄OCR适配；句柄和审计保持private，不提供任意数据库回调。
final class OCRLocalStore: OCRPersistencePort, Sendable {
    private let queue: DatabaseQueue
    private let scope: LibraryScope
    private let audit: WriteAuditState
    init(queue: DatabaseQueue, scope: LibraryScope, audit: WriteAuditState) { self.queue = queue; self.scope = scope; self.audit = audit }

    func readOCRJob(_ reference: OCRJobRef) throws -> OCRJobSnapshot? {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        do { return try queue.read { db in try validate(db); return try job(reference, in: db) } }
        catch { throw TemporaryTaskStore.mapped(error) }
    }
    func listOCRJobs(source: ContentVersionRef, limit: Int, after: InvocationID?) throws -> OCRJobPage {
        guard source.object.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        do { return try queue.read { db in
            try validate(db)
            let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM ocr_jobs WHERE library=? AND invocation>? ORDER BY invocation",
                arguments: [scope.library.rawValue.uuidString, after?.rawValue.uuidString ?? ""])
            var items: [OCRJobSnapshot] = []
            while let row = try cursor.next() {
                let value = try OCRStoreValidation.snapshot(row, scope: scope)
                if value.definition.pages.contains(where: { $0.source == source }) {
                    if items.count == limit { return .init(items: items, next: items.last?.definition.reference.invocation) }
                    items.append(value)
                }
            }
            return .init(items: items, next: nil)
        } } catch { throw TemporaryTaskStore.mapped(error) }
    }
    func resolveOCR(_ reference: CommitRequestRef) throws -> CommitOutcome<OCRJobSnapshot>? {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        do { return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(reference, in: db), kind != .ocr { return .rejected(.requestIdentityMismatch) }
            return try OCRRequestRecord.read(reference, in: db, scope: scope)?.outcome
        } } catch { throw TemporaryTaskStore.mapped(error) }
    }
    func commitOCR(_ request: LocalOCRRequest) throws -> CommitOutcome<OCRJobSnapshot> {
        guard request.reference.library == scope.library, request.mutation.job.library == scope.library else { return .rejected(.scopeMismatch) }
        let input = try OCRSnapshotCoding.encode(request)
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: CommitOutcome<OCRJobSnapshot>?, stamp: WriteAuditStamp?
            var attempted = false
            do {
                try db.inTransaction(.immediate) {
                    try validate(db); audit.didFullAudit()
                    if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .ocr {
                        result = .rejected(.requestIdentityMismatch)
                    } else if let previous = try OCRRequestRecord.read(request.reference, in: db, scope: scope) {
                        result = try OCRSnapshotCoding.encode(previous.request) == input ? previous.outcome : .rejected(.requestIdentityMismatch)
                    } else { result = try commitNew(request, in: db) }
                    try validate(db); audit.didFullAudit(); stamp = try WriteAuditStamp.capture(db); attempted = true; return .commit
                }
                audit.committed(stamp); return result!
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                if error as? ResourceValidation == .unavailableLifecycle { return .rejected(.referenceUnavailable) }
                if let error = error as? OCRValidation { return .rejected(error == .staleRevision ? .expectedStateMismatch : .invalidInput) }
                if let error = error as? TaskPersistenceError, error == .duplicateIdentity { return .rejected(.expectedStateMismatch) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }
    private func validate(_ db: Database) throws {
        try WriteAuditStamp.validateNamespace(db); try TaskStoreSchema.validateExisting(db, scope: scope)
    }
    private func job(_ reference: OCRJobRef, in db: Database) throws -> OCRJobSnapshot? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM ocr_jobs WHERE library=? AND invocation=?",
            arguments: [scope.library.rawValue.uuidString, reference.invocation.rawValue.uuidString]) else { return nil }
        return try OCRStoreValidation.snapshot(row, scope: scope)
    }
    private func commitNew(_ request: LocalOCRRequest, in db: Database) throws -> CommitOutcome<OCRJobSnapshot> {
        let reference = request.mutation.job, baseline = try job(reference, in: db)
        var reservation: (target: CommitRequestRef, source: CommitRequestRef)?
        if case .edit(let change) = request.mutation, case .bindTarget(let target) = change.edit {
            guard target.reference != request.reference else { throw OCRValidation.invalidTarget }
            try validateBinding(target, in: db)
            if case .taskDescription(let append) = target {
                try OCRTaskDescriptionClaim.validateInitialTarget(append, in: db)
                reservation = try (append.reference, OCRTaskDescriptionClaim.source(of: reference, in: db))
            }
        }
        let change = try OCRPreparation.apply(request.mutation, current: baseline)
        try OCRStoreValidation.validateSources(change.snapshot.definition, in: db, scope: scope)
        try OCRStoreValidation.requireActiveSources(change.snapshot.definition, in: db, scope: scope)
        let record = OCRRequestRecord(request: request, baseline: baseline, change: change)
        if change.changed { try write(change.snapshot, old: baseline, request: request.reference, in: db) }
        try record.insert(in: db)
        if let reservation {
            try OCRTaskDescriptionClaim.insert(reservation.target, parent: request, source: reservation.source, in: db)
        }
        guard let saved = try job(reference, in: db), let savedRecord = try OCRRequestRecord.read(request.reference, in: db, scope: scope),
              try record.matches(savedRecord), try OCRSnapshotCoding.encode(saved) == OCRSnapshotCoding.encode(change.snapshot) else {
            throw TaskPersistenceError.corruptRecord
        }
        if let commit = record.commitID { return .committed(.init(request: request.reference, commit: commit, output: change.snapshot)) }
        return record.outcome
    }
    private func validateBinding(_ target: OCRTargetRequest, in db: Database) throws {
        if case .taskDescription = target {
            guard try LocalRequestLedger.kind(target.reference, in: db) == nil,
                  try OCRStoreValidation.allowsCapture([target.reference], creating: [], in: db, scope: scope) else {
                throw OCRValidation.invalidTarget
            }
            return
        }
        guard let kind = try LocalRequestLedger.kind(target.reference, in: db) else {
            if case .task(let request) = target {
                let task = request.mutation.target.task
                if let row = try Row.fetchOne(db, sql: "SELECT * FROM tasks WHERE library=? AND object=?",
                    arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString]) {
                    let definition = try TaskStoreRowValidation.definition(row, reference: task)
                    guard !definition.isRecycled, definition.lifecycle?.revision == request.lifecycleRevision else {
                        throw OCRValidation.staleRevision
                    }
                }
            }
            return
        }
        switch target {
        case .task(let request):
            guard kind == .task, let saved = try TaskRequestRecord.read(request.reference, in: db, scope: scope),
                  try TaskAggregateCoding.encode(saved.request) == TaskAggregateCoding.encode(request) else { throw OCRValidation.invalidTarget }
        case .record(let request):
            guard kind == .record, let saved = try RecordRequestRecord.read(request.reference, in: db, scope: scope),
                  try RecordSnapshotCoding.encode(saved.request) == RecordSnapshotCoding.encode(request) else { throw OCRValidation.invalidTarget }
        case .taskDescription: throw TaskPersistenceError.corruptRecord
        }
    }
    private func write(_ value: OCRJobSnapshot, old: OCRJobSnapshot?, request: CommitRequestRef, in db: Database) throws {
        let reference = value.definition.reference
        if let old {
            try db.execute(sql: """
                UPDATE ocr_jobs SET revision=?,request_invocation=?,request_id=?,payload=? WHERE library=? AND invocation=? AND revision=?
                """, arguments: [value.revision.rawValue.uuidString, request.invocation.rawValue.uuidString, request.request.rawValue.uuidString,
                    try OCRSnapshotCoding.encode(value), scope.library.rawValue.uuidString, reference.invocation.rawValue.uuidString,
                    old.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw OCRValidation.staleRevision }
        } else {
            try db.execute(sql: "INSERT INTO ocr_jobs(library,invocation,revision,request_invocation,request_id,payload) VALUES (?,?,?,?,?,?)",
                arguments: [scope.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, value.revision.rawValue.uuidString,
                    request.invocation.rawValue.uuidString, request.request.rawValue.uuidString, try OCRSnapshotCoding.encode(value)])
        }
    }
}

extension TemporaryTaskStore: OCRPersistencePort {
    public func readOCRJob(_ reference: OCRJobRef) throws -> OCRJobSnapshot? { try ocrStore.readOCRJob(reference) }
    public func listOCRJobs(source: ContentVersionRef, limit: Int, after: InvocationID?) throws -> OCRJobPage {
        try ocrStore.listOCRJobs(source: source, limit: limit, after: after)
    }
    public func commitOCR(_ request: LocalOCRRequest) throws -> CommitOutcome<OCRJobSnapshot> { try ocrStore.commitOCR(request) }
    public func resolveOCR(_ reference: CommitRequestRef) throws -> CommitOutcome<OCRJobSnapshot>? { try ocrStore.resolveOCR(reference) }
}

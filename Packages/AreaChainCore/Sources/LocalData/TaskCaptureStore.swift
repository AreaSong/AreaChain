import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskCaptureStore: Sendable {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState

    private struct Refusal: Error { let rejection: CommitRejection }

    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskCaptureResult>? {
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try store.validateAggregateRead(db)
            if let row = try TaskCaptureRows.row(ref, in: db) {
                return try .alreadyCommitted(TaskCaptureRows.receipt(row, scope: store.scope, in: db))
            }
            return try LocalRequestLedger.kind(ref, in: db).map { _ in .rejected(.requestIdentityMismatch) }
        }
    }

    func commit(_ request: LocalTaskCaptureRequest) throws -> CommitOutcome<TaskCaptureResult> {
        let ref = request.reference
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false
            var outcome: CommitOutcome<TaskCaptureResult>?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    if let row = try TaskCaptureRows.row(ref, in: db) {
                        outcome = try replay(request, row: row, in: db)
                        return .rollback
                    }
                    let input = try TaskCaptureCoding.encode(request)
                    outcome = try insert(request, input: input, in: db)
                    try store.validateAggregateRead(db)
                    attempted = true
                    return .commit
                }
                guard let outcome else { throw TaskPersistenceError.corruptRecord }
                return outcome
            } catch {
                if attempted || db.isInsideTransaction { return .indeterminate(ref) }
                if let refusal = error as? Refusal { return .rejected(refusal.rejection) }
                if error is LibraryTagError || error is LocalTaskCaptureRequest.Validation { return .rejected(.invalidInput) }
                if let rejection = store.aggregateRejection(error) { return .rejected(rejection) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }

    private func replay(_ request: LocalTaskCaptureRequest, row: Row, in db: Database) throws -> CommitOutcome<TaskCaptureResult> {
        guard let supplied = try? TaskCaptureCoding.encode(request), row["input"] as Data == supplied else {
            return .rejected(.requestIdentityMismatch)
        }
        return try .alreadyCommitted(TaskCaptureRows.receipt(row, scope: store.scope, in: db))
    }

    private func insert(_ request: LocalTaskCaptureRequest, input: Data, in db: Database) throws -> CommitOutcome<TaskCaptureResult> {
        let references = Set([request.reference] + request.childIDs.map(request.child))
        let candidates = Set(request.tags.map(\.candidate.object) + [request.member.object])
        guard try OCRStoreValidation.allowsCapture(references, creating: candidates, in: db, scope: store.scope) else {
            throw Refusal(rejection: .requestIdentityMismatch)
        }
        for ref in references {
            guard try LocalRequestLedger.kind(ref, in: db) == nil else { throw Refusal(rejection: .requestIdentityMismatch) }
        }
        guard try !TagRows.reservesObject(request.member.object, in: db) else { throw Refusal(rejection: .requestIdentityMismatch) }
        guard try store.objectKind(request.member.object, in: db) == nil else { throw Refusal(rejection: .expectedStateMismatch) }
        let task = try requireCommit(store.commitNew(request.taskCreation, in: db))
        let tags = try request.effectiveTags().map { try attach($0, request: request, in: db) }
        let result = TaskCaptureResult(task: task, tags: tags)
        try TaskCaptureRows.insert(request, input: input, result: result, in: db)
        return .committed(.init(request: request.reference, commit: task.commit, output: result))
    }

    private func attach(_ draft: TaskCaptureTagDraft, request: LocalTaskCaptureRequest, in db: Database) throws -> TaskCaptureTagResult {
        let tags = store.tagStore
        let tag: LibraryTag
        let creation: CommitReceipt<TagStoredValue>?
        if let existing = try tags.findName(draft.name, in: db) {
            tag = existing
            creation = nil
        } else {
            tag = try LibraryTag(reference: draft.candidate, name: draft.name)
            creation = try requireCommit(tags.apply(.init(reference: request.child(draft.createRequest), mutation: .create(tag)), in: db))
        }
        let attachment = try requireCommit(tags.apply(request.attachment(draft, tag: tag), in: db))
        return .init(creation: creation, attachment: attachment)
    }

    private func requireCommit<Output>(_ outcome: CommitOutcome<Output>) throws -> CommitReceipt<Output> {
        switch outcome {
        case .committed(let receipt): return receipt
        case .rejected(let rejection): throw Refusal(rejection: rejection)
        default: throw TaskPersistenceError.corruptRecord
        }
    }
}

extension TemporaryTaskStore: TaskCapturePersistencePort {
    public func commitTaskCapture(_ request: LocalTaskCaptureRequest) throws -> CommitOutcome<TaskCaptureResult> {
        try taskCaptureStore.commit(request)
    }

    public func resolveTaskCapture(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskCaptureResult>? {
        try taskCaptureStore.resolve(reference)
    }
}

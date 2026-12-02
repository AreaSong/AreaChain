import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore: TaskDefinitionContentPort {
    public func readTaskDefinitionContent(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent { try taskDefinitionStore.read(lookup) }

    public func listTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        try taskDefinitionStore.list(limit: limit, after: after)
    }

    public func commitTaskDefinition(_ request: TaskDefinitionRequest) throws -> CommitOutcome<TaskDefinitionContent> {
        try taskDefinitionStore.commit(request)
    }

    public func resolveTaskDefinition(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try taskDefinitionStore.resolve(reference)
    }
}

extension TemporaryTaskStore: OCRTaskDescriptionOutputPort {
    public func commitOCRTaskDescription(job: OCRJobRef, request: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent> {
        try taskDefinitionStore.publish(job: job, reference: request)
    }

    public func resolveOCRTaskDescription(job: OCRJobRef, request: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try taskDefinitionStore.resolve(job: job, reference: request)
    }
}

extension TemporaryTaskStore: TaskDefinitionFilteredPriorityPort {
    public func commitTaskDefinitionPriority(_ request: TaskDefinitionRequest, requiring selection: TaskListFilterSelection,
                                             derived: TaskRecurrenceSelection?) throws -> CommitOutcome<TaskDefinitionContent> {
        try taskDefinitionStore.commit(request, requiring: (selection, derived))
    }
}

struct TaskDefinitionStore {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState

    func read(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent {
        try store.validateTargetScope(lookup)
        do {
            return try queue.read { db in
                try store.validateAggregateRead(db)
                return try store.definitionContent(lookup, in: db)
            }
        } catch { throw TemporaryTaskStore.mapped(error) }
    }

    func list(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        do {
            return try queue.read { db in
                try store.validateAggregateRead(db)
                return try store.taskDefinitionPage(limit: limit, after: after, in: db)
            }
        } catch { throw TemporaryTaskStore.mapped(error) }
    }

    func commit(_ request: TaskDefinitionRequest,
                requiring filter: (selection: TaskListFilterSelection, derived: TaskRecurrenceSelection?)? = nil)
        throws -> CommitOutcome<TaskDefinitionContent> {
        let ref = request.reference, edit = request.edit
        guard ref.library == store.scope.library, edit.expected.object.library == ref.library else { return .rejected(.scopeMismatch) }
        guard edit.restoring == nil, edit.documentContext.owner == .init(object: edit.expected.object, kind: .taskDescription) else {
            return .rejected(.invalidInput)
        }
        if let filter {
            guard edit.priority != nil, edit.title == nil, edit.documentEdits.isEmpty,
                  filter.selection.reference.task == edit.expected.object, filter.selection.evidence.library == ref.library,
                  filter.selection.evidence.filter.isActive,
                  filter.derived.map({ $0.reference == filter.selection.reference }) != false else { return .rejected(.invalidInput) }
        }
        return try transact(ref) { db in
            if try LocalRequestLedger.kind(ref, in: db) == .ocrTaskDescription { return .rejected(.requestIdentityMismatch) }
            if let saved = try TaskDefinitionRequestRecord.read(ref, in: db, scope: store.scope) {
                return saved.request == request && saved.request.edit.restoring == nil && !saved.isOCROutput
                    ? saved.outcome : .rejected(.requestIdentityMismatch)
            }
            guard try LocalRequestLedger.kind(ref, in: db) == nil,
                  try OCRStoreValidation.allowsCapture([ref], creating: [], in: db, scope: store.scope) else {
                return .rejected(.requestIdentityMismatch)
            }
            if let filter { try store.qualifyFilteredDefinitionPriority(filter.selection, derived: filter.derived, in: db) }
            return try store.commitTaskDefinitionNew(request, in: db)
        }
    }

    func publish(job: OCRJobRef, reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent> {
        guard job.library == store.scope.library, reference.library == job.library else { return .rejected(.scopeMismatch) }
        return try transact(reference) { db in
            guard let claim = try OCRTaskDescriptionClaim.read(reference, in: db), claim.job == job else {
                return .rejected(.requestIdentityMismatch)
            }
            let request = try claim.authorize(in: db, scope: store.scope)
            if let saved = try TaskDefinitionRequestRecord.read(reference, in: db, scope: store.scope) {
                guard saved.isOCROutput, saved.request == request else { throw TaskPersistenceError.corruptRecord }
                return saved.outcome
            }
            return try store.commitTaskDefinitionNew(request, ocrClaim: claim, in: db)
        }
    }

    func resolve(job: OCRJobRef, reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        guard job.library == store.scope.library, reference.library == job.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try store.validateAggregateRead(db)
            guard let claim = try OCRTaskDescriptionClaim.read(reference, in: db), claim.job == job else {
                return .rejected(.requestIdentityMismatch)
            }
            let request = try claim.authorize(in: db, scope: store.scope)
            guard let saved = try TaskDefinitionRequestRecord.read(reference, in: db, scope: store.scope) else { return nil }
            guard saved.isOCROutput, saved.request == request else { throw TaskPersistenceError.corruptRecord }
            return saved.outcome
        }
    }

    func transact(_ ref: CommitRequestRef, _ apply: (Database) throws -> CommitOutcome<TaskDefinitionContent>) throws
        -> CommitOutcome<TaskDefinitionContent> {
        try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var committing = false
            var outcome: CommitOutcome<TaskDefinitionContent>?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    let result = try apply(db)
                    outcome = result
                    if case .rejected = result { return .rollback }
                    if case .alreadyCommitted = result { return .rollback }
                    try store.validateAggregateRead(db)
                    committing = true
                    return .commit
                }
                guard let outcome else { throw TaskPersistenceError.corruptRecord }
                return outcome
            } catch {
                if committing || db.isInsideTransaction { return .indeterminate(ref) }
                if let rejection = store.aggregateRejection(error) { return .rejected(rejection) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }

    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try store.validateAggregateRead(db)
            if try LocalRequestLedger.kind(ref, in: db) == .ocrTaskDescription { return .rejected(.requestIdentityMismatch) }
            if let saved = try TaskDefinitionRequestRecord.read(ref, in: db, scope: store.scope) {
                return saved.request.edit.restoring == nil && !saved.isOCROutput ? saved.outcome : .rejected(.requestIdentityMismatch)
            }
            return try LocalRequestLedger.kind(ref, in: db).map { _ in .rejected(.requestIdentityMismatch) }
        }
    }
}

extension TemporaryTaskStore {
    func commitTaskDefinitionNew(_ request: TaskDefinitionRequest, history: BusinessHistoryCommand? = nil,
                                 ocrClaim: OCRTaskDescriptionClaim? = nil, in db: Database) throws
        -> CommitOutcome<TaskDefinitionContent> {
        guard (history == nil) == (request.edit.restoring == nil), history.map({ $0.reference == request.reference }) ?? true else {
            throw TaskPersistenceError.corruptRecord
        }
        if let ocrClaim {
            try OCRStoreValidation.requireActiveSources(forTarget: request.reference, in: db, scope: scope)
            guard history == nil, try ocrClaim.authorize(in: db, scope: scope) == request else { throw TaskPersistenceError.corruptRecord }
        }
        guard let current = try definitionContent(request.edit.expected.object, in: db), !current.definition.isRecycled else {
            throw TaskPersistenceError.missingObject
        }
        let output = try TaskDefinitionPreparation.apply(request.edit, to: current)
        let commit = current == output ? nil : CommitID.fresh()
        if ocrClaim != nil, commit == nil || current.definition != output.definition { throw TaskPersistenceError.corruptRecord }
        if commit != nil {
            if history != nil { try validateRestoredReferences(from: current.document, to: output.document, in: db) }
            try updateTaskDefinitionContent(output, baseline: current, in: db)
        }
        try TaskDefinitionRequestRecord(request: request, baseline: current, output: output, commit: commit, isOCROutput: ocrClaim != nil)
            .insert(in: db, history: history)
        guard try definitionContent(request.edit.expected.object, in: db) == output else { throw TaskPersistenceError.corruptRecord }
        if let commit { return .committed(.init(request: request.reference, commit: commit, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }
}

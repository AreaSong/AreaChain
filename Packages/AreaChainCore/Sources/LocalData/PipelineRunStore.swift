import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct PipelineRunStore: Sendable {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState
    private var scope: LibraryScope { store.scope }

    func begin(_ intent: PipelineRunIntent) throws -> PipelineRunWrite {
        guard intent.query.query.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try write(intent.id) { db in
            if let old = try PipelineRunRecord.read(intent.id, in: db, scope: scope) {
                guard try PipelineRunCoding.encode(old.intent) == PipelineRunCoding.encode(intent), old.intent.steps.count == intent.steps.count,
                      try zip(old.intent.steps, intent.steps).allSatisfy({ try PipelineRunCoding.encode($0) == PipelineRunCoding.encode($1) }) else {
                    throw PipelineRunError.mismatchedIntent
                }
                return
            }
            try PipelineRunRecord.validateIntent(intent)
            try verifyInitialTags(intent, in: db)
            try db.execute(sql: "INSERT INTO pipeline_runs(library,run,revision,phase,intent) VALUES (?,?,1,'waiting',?)",
                arguments: PipelineRunRecord.keys(intent.id, scope: scope) + [try PipelineRunCoding.encode(intent)])
            let ordinal = db.lastInsertedRowID
            try db.execute(sql: "UPDATE store_scope SET pipeline_head=? WHERE pipeline_head+1=?", arguments: [ordinal, ordinal])
            guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
            for (index, step) in intent.steps.enumerated() {
                try db.execute(sql: "INSERT INTO pipeline_run_steps(library,run,step_index,binding) VALUES (?,?,?,?)",
                    arguments: PipelineRunRecord.keys(intent.id, scope: scope) + [index, try PipelineRunCoding.encode(step)])
            }
        }
    }

    func read(_ id: InvocationID) throws -> PipelineRunSnapshot? {
        try queue.read { db in
            try store.validateAggregateRead(db)
            return try PipelineRunRecord.read(id, in: db, scope: scope)
        }
    }

    func list(limit: Int, before: Int64?) throws -> [PipelineRunSummary] {
        guard (1...100).contains(limit), before.map({ $0 > 0 }) ?? true else { throw PipelineRunError.invalidTransition }
        return try queue.read { db in
            try store.validateAggregateRead(db)
            let rows = try Row.fetchCursor(db, sql: """
                SELECT ordinal,revision,phase,checkpoint,intent FROM pipeline_runs WHERE library=? AND ordinal<? ORDER BY ordinal DESC LIMIT ?
                """,
                arguments: [scope.library.rawValue.uuidString, before ?? Int64.max, limit])
            var summaries: [PipelineRunSummary] = []
            while let row = try rows.next() {
                let intent = try PipelineRunCoding.intent(from: row["intent"], steps: [])
                guard let phase = PipelineRunPhase(rawValue: row["phase"]) else { throw TaskPersistenceError.corruptRecord }
                let checkpoint: Int = row["checkpoint"]
                summaries.append(.init(library: scope.library, version: .init(id: intent.id, revision: row["revision"]),
                    ordinal: row["ordinal"], phase: phase, completedSteps: phase == .completed ? 3 : min(2, checkpoint),
                    submittedAt: intent.submittedAt, source: String(intent.source.prefix(160))))
            }
            return summaries
        }
    }

    func update(_ version: PipelineRunVersion, _ update: PipelineRunUpdate) throws -> PipelineRunWrite {
        try write(version.id) { db in
            guard let run = try PipelineRunRecord.read(version.id, in: db, scope: scope) else { throw PipelineRunError.staleVersion }
            if case .commit = update, run.phase == .completed, version.revision == run.version.revision - 1 { return }
            if case .search(let supplied) = update, let saved = run.search, saved.pipelineWitness?.version == version {
                guard supplied == saved else { throw PipelineRunError.invalidOutput }
                return
            }
            guard run.version == version, version.revision < Int64.max else { throw PipelineRunError.staleVersion }
            try apply(update, to: run, in: db)
        }
    }

    private func apply(_ update: PipelineRunUpdate, to run: PipelineRunSnapshot, in db: Database) throws {
        switch update {
        case .pause:
            guard run.phase == .waiting else { throw PipelineRunError.invalidTransition }
            try changePhase(.paused, run: run, in: db)
        case .cancel:
            guard run.phase == .waiting || run.phase == .paused else { throw PipelineRunError.invalidTransition }
            try changePhase(.cancelled, run: run, in: db)
        case .resume:
            try PipelineRunRecord.validateIntent(run.intent)
            guard run.phase == .waiting || run.phase == .paused else { throw PipelineRunError.invalidTransition }
            try changePhase(.waiting, run: run, in: db)
        default:
            try PipelineRunRecord.validateIntent(run.intent)
            guard run.phase == .waiting else { throw PipelineRunError.invalidTransition }
            try execute(update, run: run, in: db)
        }
    }

    private func execute(_ update: PipelineRunUpdate, run: PipelineRunSnapshot, in db: Database) throws {
        switch update {
        case .search(let value):
            guard run.search == nil else { throw PipelineRunError.invalidTransition }
            guard value.pipelineWitness.map({ $0.version == run.version && $0.connection == store.listReadConnection }) != false else {
                throw PipelineRunError.invalidOutput
            }
            try seal(.contentSearch, data: PipelineRunRecord.encodeSearch(value, for: run.intent), run: run, in: db)
        case .tasks(let value):
            guard run.search != nil, run.tasks == nil else { throw PipelineRunError.invalidTransition }
            try seal(.taskSearchMatches, data: PipelineRunRecord.encodeTasks(value, search: run.search,
                current: run.intent.usesCurrentQuery), run: run, in: db)
        case .prepare:
            do { try prepare(run, in: db) }
            catch PipelineRunError.staleTarget where run.intent.query.query.hasFilters {
                try changePhase(.rejected, run: run, reason: .expectedStateMismatch, in: db)
            }
        case .commit: try commit(run, in: db)
        default: throw PipelineRunError.invalidTransition
        }
    }

    private func seal(_ port: CommandPortType, data: Data, run: PipelineRunSnapshot, in db: Database) throws {
        guard let index = run.intent.steps.firstIndex(where: { $0.registration.syntax.output == port }) else {
            throw PipelineRunError.invalidTransition
        }
        try db.execute(sql: """
            UPDATE pipeline_run_steps SET output_kind=?,output=? WHERE library=? AND run=? AND step_index=? AND output_kind IS NULL
            """, arguments: [port.rawValue, data] + stepKeys(run, index: index))
        guard db.changesCount == 1 else { throw PipelineRunError.staleVersion }
        try advance(run, at: index, in: db)
    }

    private func advance(_ run: PipelineRunSnapshot, at index: Int, in db: Database) throws {
        try db.execute(sql: """
            UPDATE pipeline_runs SET revision=revision+1, checkpoint=checkpoint+1 WHERE library=? AND run=? AND revision=? AND checkpoint=?
            """, arguments: updateKeys(run) + [index])
        guard db.changesCount == 1 else { throw PipelineRunError.staleVersion }
    }

    private func prepare(_ run: PipelineRunSnapshot, in db: Database) throws {
        guard run.prepared == nil, let tasks = run.tasks, tasks.count == 1, let hit = tasks.first, let body = hit.documentVersion else {
            throw PipelineRunError.invalidTransition
        }
        try qualifyFilteredTarget(run, in: db)
        let actual = try currentTarget(hit, in: db)
        let now = try Instant(Date())
        let reference = CommitRequestRef(library: scope.library, invocation: run.intent.id, request: .fresh())
        guard try LocalRequestLedger.kind(reference, in: db) == nil else { throw PipelineRunError.mismatchedIntent }
        let edit = TaskAggregateStateEdit(reference: actual.occurrence.reference, command: .complete,
            context: .init(expectedRevision: actual.occurrence.revision, newRevision: .fresh()),
            fact: .init(occurredAt: .known(now), recordedAt: now, source: .user),
            completionTarget: .init(definition: hit.object.revision, document: body.contentRevision))
        let request = LocalTaskRequest(reference: reference, mutation: .state(edit), lifecycleRevision: actual.definition.lifecycle?.revision)
        let index = try writeIndex(run)
        try db.execute(sql: """
            UPDATE pipeline_run_steps SET write_request=?,prepared=? WHERE library=? AND run=? AND step_index=? AND prepared IS NULL
            """, arguments: [reference.request.rawValue.uuidString, try TaskAggregateCoding.encode(request)] + stepKeys(run, index: index))
        guard db.changesCount == 1 else { throw PipelineRunError.staleVersion }
        try advance(run, at: index, in: db)
    }

    private func currentTarget(_ hit: ContentSearchHit, in db: Database) throws -> TaskAggregateSnapshot {
        let actual: TaskAggregateSnapshot
        do { actual = try store.targetAggregate(.definition(hit.object.object), in: db) }
        catch is TaskTargetLookupError { throw PipelineRunError.staleTarget }
        guard actual.definition.reference == hit.object, actual.document.version == hit.documentVersion else {
            throw PipelineRunError.staleTarget
        }
        return actual
    }

    private func commit(_ run: PipelineRunSnapshot, in db: Database) throws {
        guard let request = run.prepared else { throw PipelineRunError.invalidTransition }
        var outcome: CommitOutcome<TaskAggregateSnapshot>?
        do {
            if run.intent.query.query.hasFilters {
                try qualifyFilteredTarget(run, in: db)
                guard let hit = run.tasks?.first, try currentTarget(hit, in: db).occurrence.reference == request.mutation.target else {
                    throw PipelineRunError.staleTarget
                }
            }
            try db.inSavepoint {
                outcome = try store.commitNew(request, in: db)
                if case .rejected = outcome { return .rollback }
                return .commit
            }
        } catch PipelineRunError.staleTarget {
            outcome = .rejected(.expectedStateMismatch)
        } catch {
            guard let rejection = store.aggregateRejection(error), rejection != .unavailable else { throw error }
            outcome = .rejected(rejection)
        }
        switch outcome {
        case .committed, .noChange:
            try db.execute(sql: """
                UPDATE pipeline_run_steps SET output_kind='taskReceipt' WHERE library=? AND run=? AND step_index=? AND output_kind IS NULL
                """, arguments: stepKeys(run, index: writeIndex(run)))
            guard db.changesCount == 1 else { throw PipelineRunError.staleVersion }
            try changePhase(.completed, run: run, in: db)
        case .rejected(let reason): try changePhase(.rejected, run: run, reason: reason, in: db)
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    private func changePhase(_ phase: PipelineRunPhase, run: PipelineRunSnapshot, reason: CommitRejection? = nil, in db: Database) throws {
        try db.execute(sql: "UPDATE pipeline_runs SET revision=revision+1,phase=?,rejection=? WHERE library=? AND run=? AND revision=?",
            arguments: [phase.rawValue, reason?.rawValue] + updateKeys(run))
        guard db.changesCount == 1 else { throw PipelineRunError.staleVersion }
    }

    private func updateKeys(_ run: PipelineRunSnapshot) -> StatementArguments {
        PipelineRunRecord.keys(run.intent.id, scope: scope) + [run.version.revision]
    }

    private func stepKeys(_ run: PipelineRunSnapshot, index: Int) -> StatementArguments {
        PipelineRunRecord.keys(run.intent.id, scope: scope) + [index]
    }

    private func writeIndex(_ run: PipelineRunSnapshot) throws -> Int {
        guard let index = run.intent.steps.firstIndex(where: { $0.registration.contract.id == PipelineCompletionContract.complete.contract.id }) else {
            throw PipelineRunError.invalidTransition
        }
        return index
    }

    private func write(_ id: InvocationID, _ operation: (Database) throws -> Void) throws -> PipelineRunWrite {
        try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false, snapshot: PipelineRunSnapshot?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    try operation(db)
                    try store.validateAggregateRead(db)
                    snapshot = try PipelineRunRecord.read(id, in: db, scope: scope)
                    attempted = true
                    return .commit
                }
                guard let snapshot else { throw TaskPersistenceError.corruptRecord }
                return .confirmed(snapshot)
            } catch {
                if attempted || db.isInsideTransaction { return .unknown }
                if let failure = error as? PipelineRunError { throw failure }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }
}

extension TemporaryTaskStore: PipelineRunPersistencePort {
    public func beginPipelineRun(_ intent: PipelineRunIntent) throws -> PipelineRunWrite { try pipelineStore.begin(intent) }
    public func readPipelineRun(_ id: InvocationID) throws -> PipelineRunSnapshot? { try pipelineStore.read(id) }
    public func listPipelineRuns(limit: Int, before: Int64?) throws -> [PipelineRunSummary] { try pipelineStore.list(limit: limit, before: before) }
    public func readPipelineSearch(_ version: PipelineRunVersion, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        try pipelineStore.readSearch(version, cancellation: cancellation)
    }
    public func updatePipelineRun(_ version: PipelineRunVersion, _ update: PipelineRunUpdate) throws -> PipelineRunWrite {
        try pipelineStore.update(version, update)
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum PipelineRunRecord {
    static let schema = ["""
        CREATE TABLE pipeline_runs (
            ordinal INTEGER PRIMARY KEY, library TEXT NOT NULL, run TEXT NOT NULL, revision INTEGER NOT NULL CHECK(revision > 0),
            phase TEXT NOT NULL CHECK(phase IN ('waiting','paused','cancelled','completed','rejected')),
            checkpoint INTEGER NOT NULL DEFAULT 0 CHECK(checkpoint >= 0), intent BLOB NOT NULL, rejection TEXT,
            UNIQUE(library,run), FOREIGN KEY(library) REFERENCES store_scope(library))
        """, """
        CREATE TABLE pipeline_run_steps (
            library TEXT NOT NULL, run TEXT NOT NULL, step_index INTEGER NOT NULL CHECK(step_index >= 0),
            binding BLOB NOT NULL, output_kind TEXT, output BLOB, write_request TEXT, prepared BLOB,
            PRIMARY KEY(library,run,step_index), UNIQUE(library,run,write_request),
            FOREIGN KEY(library,run) REFERENCES pipeline_runs(library,run))
        """]

    static func keys(_ id: InvocationID, scope: LibraryScope) -> StatementArguments {
        [scope.library.rawValue.uuidString, id.rawValue.uuidString]
    }

    static func read(_ id: InvocationID, in db: Database, scope: LibraryScope) throws -> PipelineRunSnapshot? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM pipeline_runs WHERE library=? AND run=?", arguments: keys(id, scope: scope))
        return try row.map { try decoded($0, in: db, scope: scope) }
    }

    static func isReserved(_ ref: CommitRequestRef, in db: Database) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT 1 FROM pipeline_run_steps WHERE library=? AND run=? AND write_request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString]) != nil
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM pipeline_runs ORDER BY ordinal")
        var ordinal: Int64 = 0
        while let row = try rows.next() {
            try cancellation?.check()
            let run = try decoded(row, in: db, scope: scope)
            guard run.ordinal == ordinal + 1 else { throw TaskPersistenceError.corruptRecord }
            ordinal = run.ordinal
        }
        guard try Int64.fetchOne(db, sql: "SELECT pipeline_head FROM store_scope") == ordinal else { throw TaskPersistenceError.corruptRecord }
    }

    private static let maximumOutputBytes = 32 * 1024 * 1024
    // 读取历史输出沿其编码格式。只有继续执行才要求当前注册契约。
    private static let formatOneActions = ["search.query", "search.tasks", "task.complete"]

    static func decoded(_ row: Row, in db: Database, scope: LibraryScope) throws -> PipelineRunSnapshot {
        let source: Data = row["intent"], ordinal: Int64 = row["ordinal"], revision: Int64 = row["revision"]
        guard source.count <= 64 * 1024, ordinal > 0, revision > 0,
              let phase = PipelineRunPhase(rawValue: row["phase"]) else { throw TaskPersistenceError.corruptRecord }
        let id = try InvocationID(rawValue: ParentTopologyHistory.canonicalUUID(row["run"]))
        let steps = try stepRows(id, in: db, scope: scope)
        let intent = try PipelineRunCoding.intent(from: source, steps: steps.map(\.binding))
        guard row["library"] as String == scope.library.rawValue.uuidString, intent.query.query.library == scope.library,
              intent.id == id else { throw TaskPersistenceError.corruptRecord }
        try validateIntent(intent, supported: false)
        let search = try steps[0].output(.contentSearch).map {
            try PipelineRunCoding.search(from: $0, query: intent.query.query, current: intent.usesCurrentQuery)
        }
        if let search {
            try validateSearch(search, for: intent)
            guard search.pipelineWitness.map({ $0.version.revision < revision }) != false else { throw TaskPersistenceError.corruptRecord }
        }
        let tasks = try steps[1].output(.taskSearchMatches).map {
            try PipelineRunCoding.hits(from: $0, library: scope.library, current: intent.usesCurrentQuery)
        }
        if let tasks, tasks != search?.completeHits(of: .task) { throw TaskPersistenceError.corruptRecord }
        let prepared = try steps[2].prepared.map(TaskAggregateCoding.request(from:))
        let proposed = steps[2].writeRequest
        let checkpoint = prepared != nil ? 3 : tasks != nil ? 2 : search != nil ? 1 : 0
        guard row["checkpoint"] as Int == checkpoint, proposed == prepared?.reference.request.rawValue.uuidString,
              steps[2].payload == nil, steps[2].outputKind == (phase == .completed ? "taskReceipt" : nil) else {
            throw TaskPersistenceError.corruptRecord
        }
        if let prepared { try validatePrepared(prepared, intent: intent, tasks: tasks, in: db) }
        let deniedBeforeWrite = intent.usesCurrentQuery && intent.query.query.hasFilters && tasks?.count == 1 && tasks?.first?.documentVersion != nil
        let result = try readResult(row["rejection"], phase: phase, prepared: prepared, deniedBeforeWrite: deniedBeforeWrite, in: db, scope: scope)
        return .init(intent: intent, ordinal: ordinal, revision: revision, phase: phase, search: search, tasks: tasks,
            prepared: prepared, result: result)
    }

    private struct StepRow {
        let binding: BoundCommandStep
        let outputKind: String?
        let payload: Data?
        let writeRequest: String?
        let prepared: Data?

        func output(_ port: CommandPortType) throws -> Data? {
            guard writeRequest == nil, prepared == nil, outputKind == (payload == nil ? nil : port.rawValue) else {
                throw TaskPersistenceError.corruptRecord
            }
            return payload
        }
    }

    private static func stepRows(_ id: InvocationID, in db: Database, scope: LibraryScope) throws -> [StepRow] {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM pipeline_run_steps WHERE library=? AND run=? ORDER BY step_index LIMIT ?",
            arguments: keys(id, scope: scope) + [CommandBinder.maximumSteps + 1])
        guard rows.count == formatOneActions.count else { throw TaskPersistenceError.corruptRecord }
        return try rows.enumerated().map { index, row in
            let binding: Data = row["binding"], payload: Data? = row["output"], prepared: Data? = row["prepared"]
            guard row["step_index"] as Int == index, binding.count <= 64 * 1024,
                  payload.map({ $0.count <= maximumOutputBytes }) ?? true, prepared.map({ $0.count <= 64 * 1024 }) ?? true else {
                throw TaskPersistenceError.corruptRecord
            }
            return .init(binding: try PipelineRunCoding.step(from: binding), outputKind: row["output_kind"], payload: payload,
                writeRequest: row["write_request"], prepared: prepared)
        }
    }

    static func validateIntent(_ intent: PipelineRunIntent, supported: Bool = true) throws {
        let query = intent.query.query, budget = intent.query.budget
        guard intent.usesCurrentQuery || (!query.hasFilters && intent.tagBindings.isEmpty),
              intent.source.utf8.count <= 16 * 1024, query.text.utf8.count <= 16 * 1024, query.localeIdentifier.utf8.count <= 128,
              query.hasConditions, !query.localeIdentifier.isEmpty,
              (1...10_000).contains(budget.maxObjects), (1...2_000).contains(budget.maxMatches),
              intent.registrations.map(\.contract.id) == formatOneActions,
              intent.registrations.map(\.syntax.output) == [.contentSearch, .taskSearchMatches, .none],
              !supported || intent.registrations == PipelineCompletionContract.registrations ||
                  intent.registrations == PipelineCompletionContract.legacyRegistrations else { throw PipelineRunError.unsupportedPlan }
        // 这里仅核对原文和已绑定参数相符。执行和冷恢复都直接使用保存的类型化值。
        guard case .command(let syntax)? = try? CommandParser.parse(intent.source),
              let bound = try? CommandBinder.bind(syntax, registrations: intent.registrations), bound.steps.count == intent.steps.count,
              try zip(bound.steps, intent.steps).allSatisfy({ try PipelineRunCoding.encode($0) == PipelineRunCoding.encode($1) }),
              let first = bound.steps.first, let literal = try? ContentSearchFilterInput(first),
              literal.text.utf8.elementsEqual(query.text.utf8), literal.types == query.types,
              Set(intent.tagBindings) == query.directTags, intent.tagBindings.count == literal.tags.count else {
            throw PipelineRunError.unsupportedPlan
        }
        for (operand, binding) in zip(literal.tags, intent.tagBindings) {
            guard binding.library == query.library else { throw PipelineRunError.unsupportedPlan }
            if case .reference(let id) = operand, id != binding.object { throw PipelineRunError.unsupportedPlan }
        }
    }

    static func encodeSearch(_ value: ContentSearchSnapshot, for intent: PipelineRunIntent) throws -> Data {
        try validateSearch(value, for: intent)
        let encoded = try PipelineRunCoding.encode(value, current: intent.usesCurrentQuery)
        guard encoded.count <= maximumOutputBytes else { throw PipelineRunError.invalidOutput }
        return encoded
    }

    static func encodeTasks(_ value: [ContentSearchHit], search: ContentSearchSnapshot?, current: Bool) throws -> Data {
        guard value == search?.completeHits(of: .task) else { throw PipelineRunError.invalidOutput }
        let encoded = try PipelineRunCoding.encode(value, current: current)
        guard encoded.count <= maximumOutputBytes else { throw PipelineRunError.invalidOutput }
        return encoded
    }

    private static func validateSearch(_ value: ContentSearchSnapshot, for intent: PipelineRunIntent) throws {
        guard value.collectionOrigin == nil, value.readStamp == nil, value.query == intent.query.query, value.status == .complete,
              (0...intent.query.budget.maxObjects).contains(value.scannedObjects),
              value.knownCount <= min(intent.query.budget.maxMatches, value.scannedObjects) else { throw PipelineRunError.invalidOutput }
        try validateWitness(value, intent: intent)
        var previous = ""
        for hit in value.hits {
            let object = hit.object.object, key = object.object.rawValue.uuidString
            guard key > previous, object.library == value.query.library, !hit.locations.isEmpty,
                  value.query.types?.contains(hit.kind) != false,
                  value.query.hasText ? !hit.locations.contains(.object) : hit.locations == [.object],
                  hit.documentVersion.map({ $0.object == object }) != false, hit.resourceVersion.map({ $0.object == object }) != false,
                  hit.locations.allSatisfy({ if case .body(let position) = $0 { position.owner == object } else { true } }) else {
                throw PipelineRunError.invalidOutput
            }
            previous = key
        }
    }

    private static func validateWitness(_ value: ContentSearchSnapshot, intent: PipelineRunIntent) throws {
        guard intent.query.query.hasFilters else {
            guard value.pipelineWitness == nil else { throw PipelineRunError.invalidOutput }
            return
        }
        let expected = value.completeHits(of: .task)?.count == 1 ? value.query.directTags : []
        guard let witness = value.pipelineWitness, witness.version.id == intent.id, witness.version.revision > 0,
              witness.tags.map(\.tag) == expected.sorted(by: { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }),
              Set(witness.tags.map(\.relation)).count == witness.tags.count else { throw PipelineRunError.invalidOutput }
    }

    private static func validatePrepared(_ request: LocalTaskRequest, intent: PipelineRunIntent, tasks: [ContentSearchHit]?, in db: Database) throws {
        let reference = request.reference
        guard let tasks, tasks.count == 1, let hit = tasks.first, let document = hit.documentVersion,
              reference.library == intent.query.query.library, reference.invocation == intent.id,
              case .state(let edit) = request.mutation, edit.command == .complete, edit.reference.task == hit.object.object,
              edit.completionTarget == .init(definition: hit.object.revision, document: document.contentRevision),
              edit.context.expectedRevision != edit.context.newRevision, edit.fact.source == .user,
              edit.fact.occurredAt == .known(edit.fact.recordedAt),
              try !LocalRequestLedger.hasPreparedOrigin(reference, in: db),
              try !BookmarkOfflineRows.jobReserved(reference, in: db), try !BookmarkOfflineRows.assetReserved(reference, in: db) else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    private static func readResult(_ rejected: String?, phase: PipelineRunPhase, prepared: LocalTaskRequest?, deniedBeforeWrite: Bool,
                                   in db: Database, scope: LibraryScope) throws -> CommitOutcome<TaskAggregateSnapshot>? {
        let record = try prepared.flatMap { value in
            if let kind = try LocalRequestLedger.recordedKind(value.reference, in: db), kind != .task { throw TaskPersistenceError.corruptRecord }
            return try TaskRequestRecord.read(value.reference, in: db, scope: scope)
        }
        switch phase {
        case .completed:
            guard rejected == nil, let record, record.request == prepared else { throw TaskPersistenceError.corruptRecord }
            return record.outcome
        case .rejected:
            guard record == nil, let rejected, let reason = CommitRejection(rawValue: rejected),
                  prepared != nil || (deniedBeforeWrite && reason == .expectedStateMismatch) else {
                throw TaskPersistenceError.corruptRecord
            }
            return .rejected(reason)
        default:
            guard record == nil, rejected == nil else { throw TaskPersistenceError.corruptRecord }
            return nil
        }
    }
}

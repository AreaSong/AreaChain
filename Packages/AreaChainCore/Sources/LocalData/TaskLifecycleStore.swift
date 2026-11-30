import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore: TaskRecyclingPort {
    public func readRecycledTaskDefinition(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent {
        try validateTargetScope(lookup)
        return try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            let object: ObjectRef?
            switch lookup {
            case .definition(let value): object = value
            case .name(let name): object = try uniqueDefinition(named: name, recycled: true, in: db)?.reference.object
            case .occurrence: object = nil
            }
            guard let object, let current = try definitionContent(object, in: db), current.definition.isRecycled else {
                throw TaskTargetLookupError.missingTarget
            }
            return current
        }
    }

    public func listRecycledTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            return try taskDefinitionPage(limit: limit, after: after, recycled: true, in: db)
        }
    }

    public func inspectRecycledTaskDefinition(_ expected: ObjectRevisionRef) throws -> TaskDefinitionContent {
        try validate(expected.object)
        return try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            guard let current = try definitionContent(expected.object, in: db), current.definition.isRecycled,
                  current.definition.reference == expected else { throw TaskTargetLookupError.missingTarget }
            return current
        }
    }

    public func commitTaskLifecycle(_ request: TaskLifecycleRequest) throws -> CommitOutcome<TaskDefinitionContent> {
        let ref = request.reference
        guard ref.library == scope.library, request.expected.object.library == scope.library else { return .rejected(.scopeMismatch) }
        return try taskDefinitionStore.transact(ref) { db in
            if let saved = try TaskLifecycleRequestRecord.read(ref, in: db, scope: scope) {
                return saved.request == request ? saved.outcome : .rejected(.requestIdentityMismatch)
            }
            guard try LocalRequestLedger.kind(ref, in: db) == nil,
                  try OCRStoreValidation.allowsCapture([ref], creating: [], in: db, scope: scope) else {
                return .rejected(.requestIdentityMismatch)
            }
            guard let current = try definitionContent(request.expected.object, in: db) else { return .rejected(.expectedStateMismatch) }
            let output = try request.applying(to: current)
            let commit = CommitID.fresh()
            try updateTaskDefinitionContent(output, baseline: current, in: db)
            try TaskLifecycleRequestRecord(request: request, baseline: current, output: output, commit: commit).insert(in: db)
            return .committed(.init(request: ref, commit: commit, output: output))
        }
    }

    public func resolveTaskLifecycle(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        guard reference.library == scope.library else { return .rejected(.scopeMismatch) }
        return try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            if let saved = try TaskLifecycleRequestRecord.read(reference, in: db, scope: scope) { return saved.outcome }
            return try LocalRequestLedger.kind(reference, in: db).map { _ in .rejected(.requestIdentityMismatch) }
        }
    }
}

extension TemporaryTaskStore {
    func wasRecycled(at slot: DerivedTaskRecurrenceSlot, rule: TaskRecurrenceRule, task: ObjectRef,
                     in db: Database) throws -> Bool {
        guard let start = try rule.originalStart(of: slot) else {
            throw TaskRecurrenceValidation.invalidClock
        }
        // 边界相等时按账本顺序，回收时刻纳入区间而恢复时刻排除。
        return try String.fetchOne(db, sql: """
            SELECT kind FROM business_effects WHERE library=? AND object=? AND kind IN ('taskRecycle','taskRestore')
              AND occurred<=? ORDER BY occurred DESC,ordinal DESC LIMIT 1
            """, arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString,
                start.value.timeIntervalSinceReferenceDate]) == BusinessEffectKind.taskRecycle.rawValue
    }
}

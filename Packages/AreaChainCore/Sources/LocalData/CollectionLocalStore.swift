import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

final class CollectionLocalStore: Sendable {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let scope: LibraryScope
    let audit: WriteAuditState
    init(store: TemporaryTaskStore, queue: DatabaseQueue, audit: WriteAuditState) {
        self.store = store; self.queue = queue; scope = store.scope; self.audit = audit
    }
    func read(_ object: ObjectRef) throws -> ManualCollectionSnapshot? {
        try queue.read { db in try validate(db); return try CollectionStoreValidation.read(object, in: db, scope: scope) }
    }
    func target(_ target: CollectionTargetLookup, restoring: Bool = false) throws -> ManualCollectionSnapshot {
        try queue.read { db in
            try validate(db)
            let value: ManualCollectionSnapshot?
            switch target {
            case .reference(let object): value = try CollectionStoreValidation.read(object, in: db, scope: scope)
            case .name(let title):
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM collections WHERE library=? AND deleted=? ORDER BY object",
                    arguments: [scope.library.rawValue.uuidString, restoring ? 1 : 0])
                let matches = try rows.map { try CollectionStoreValidation.snapshot($0, in: db, scope: scope) }
                    .filter { $0.title.utf8.elementsEqual(title.utf8) }
                guard matches.count <= 1 else { throw TaskTargetLookupError.ambiguousName }; value = matches.first
            }
            guard let value else { throw CollectionValidation.missingCollection }
            guard restoring || !value.isDeleted else { throw CollectionValidation.deletedCollection }; return value
        }
    }
    func page(_ limit: Int, after: ObjectID?, deleted: Bool = false) throws -> CollectionPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM collections WHERE library=? AND deleted=? AND object>? ORDER BY object LIMIT ?",
                arguments: [scope.library.rawValue.uuidString, deleted ? 1 : 0, after?.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try CollectionStoreValidation.snapshot($0, in: db, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.reference.object.object : nil)
        }
    }

    func verifyRestorations(_ checks: [CollectionRestorationCheck]) throws -> [CollectionRestorationVerification] {
        for check in checks {
            try scope.validate(check.tombstone.reference.object)
            try scope.validate(check.current.reference.object)
        }
        let eligible = checks.filter { $0.tombstone.isDeleted && !$0.current.isDeleted &&
            $0.tombstone.reference.object == $0.current.reference.object }
        guard !eligible.isEmpty else { return checks.map { .init(check: $0, verified: false) } }
        return try queue.read { db in
            try validate(db)
            let objects = Set(eligible.map(\.current.reference.object))
            var heads: [ObjectRef: ManualCollectionSnapshot] = [:]
            for object in objects { heads[object] = try CollectionStoreValidation.read(object, in: db, scope: scope) }
            let matching = Set(eligible.filter { heads[$0.current.reference.object] == $0.current }.map(\.current.reference.object))
            let history = try CollectionRequestRecord.committed(for: matching, in: db, scope: scope)
            var lineages: [ObjectRef: CollectionRestorationLineage] = [:]
            for object in matching {
                if let head = heads[object], let entries = history[object] {
                    lineages[object] = .init(current: head, history: entries)
                }
            }
            return checks.map { check in
                let object = check.current.reference.object
                let verified = heads[object] == check.current && lineages[object]?.proves(from: check.tombstone) == true
                return .init(check: check, verified: verified)
            }
        }
    }
    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<ManualCollectionSnapshot>? {
        guard ref.library == scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .collection { return .rejected(.requestIdentityMismatch) }
            if try BusinessEffectLedger.read(ref, in: db, scope: scope)?.command != nil { return .rejected(.requestIdentityMismatch) }
            return try CollectionRequestRecord.read(ref, in: db, scope: scope)?.outcome
        }
    }
    func result(_ ref: CommitRequestRef) throws -> CollectionStoredResult? {
        guard ref.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .collection { throw CollectionValidation.requestIdentityMismatch }
            if try BusinessEffectLedger.read(ref, in: db, scope: scope)?.command != nil { throw CollectionValidation.requestIdentityMismatch }
            return try CollectionRequestRecord.read(ref, in: db, scope: scope)?.result
        }
    }
    func commit(_ request: LocalCollectionRequest) throws -> CommitOutcome<ManualCollectionSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.library == scope.library else { return .rejected(.scopeMismatch) }
        return try transaction(request.reference) { db, _ in try apply(request, in: db) }
    }

    func history() throws -> BusinessHistorySnapshot {
        try queue.read { db in
            try WriteAuditStamp.validateNamespace(db)
            return try TaskStoreSchema.withValidatedHistory(db, scope: scope) { $0.snapshot }
        }
    }

    func commitHistory(_ command: BusinessHistoryCommand) throws -> CommitOutcome<BusinessHistoryApplied> {
        let ref = command.reference
        guard ref.library == scope.library, command.candidate.current.object.library == scope.library else { return .rejected(.scopeMismatch) }
        let mapsTaskErrors: Bool
        if case .collection = command.candidate.current { mapsTaskErrors = false } else { mapsTaskErrors = true }
        return try transaction(ref, mapsTaskErrors: mapsTaskErrors) { db, history in
            if let existing = try historyResult(ref, in: db) {
                if case .alreadyCommitted(let receipt) = existing, receipt.output.command != command { return .rejected(.requestIdentityMismatch) }
                return existing
            }
            switch try history.appendable(command) {
            case .collection(let before, let request):
                guard try CollectionStoreValidation.read(before.reference.object, in: db, scope: scope) == before else {
                    throw CollectionValidation.staleRevision
                }
                return try confirm(apply(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.collection, in: db)
            case .occurrence(let before, let request):
                guard try store.aggregate(request.mutation.target, in: db) == before else { throw TaskPersistenceError.staleRevision }
                return try confirm(store.commitNew(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.occurrence, in: db)
            case .taskReminders(let before, let request):
                guard try store.aggregate(request.mutation.target, in: db) == before else { throw TaskPersistenceError.staleRevision }
                return try confirm(store.commitNew(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.taskReminders, in: db)
            case .taskSchedule(let before, let request):
                guard try store.aggregate(request.mutation.target, in: db) == before else { throw TaskPersistenceError.staleRevision }
                return try confirm(store.commitNew(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.taskSchedule, in: db)
            case .taskDescription(let before, let request):
                guard try store.aggregate(request.mutation.target, in: db) == before else { throw TaskPersistenceError.staleRevision }
                return try confirm(store.commitNew(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.taskDescription, in: db)
            case .taskPriority(let before, let request):
                guard try store.aggregate(request.mutation.target, in: db) == before else { throw TaskPersistenceError.staleRevision }
                return try confirm(store.commitNew(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.taskPriority, in: db)
            case .taskDefinition(let before, let request):
                guard try store.definitionContent(request.edit.expected.object, in: db) == before else {
                    throw TaskPersistenceError.staleRevision
                }
                return try confirm(store.commitTaskDefinitionNew(request, history: command, in: db), ref: ref,
                    wrap: BusinessHistoryOutput.taskDefinition, in: db)
            case .recordContent(let before, let request):
                guard try store.recordAggregate(request.mutation.target, in: db) == before else { throw TaskPersistenceError.staleRevision }
                return try confirm(store.commitNewRecord(request, history: command, in: db), ref: ref, wrap: BusinessHistoryOutput.recordContent, in: db)
            }
        }
    }

    private func confirm<Value>(_ outcome: CommitOutcome<Value>, ref: CommitRequestRef, wrap: (Value) -> BusinessHistoryOutput,
                                in db: Database) throws -> CommitOutcome<BusinessHistoryApplied> {
        switch outcome {
        case .committed(let saved):
            guard case .alreadyCommitted(let verified)? = try historyResult(ref, in: db), verified.commit == saved.commit,
                  verified.output.output == wrap(saved.output) else { throw TaskPersistenceError.corruptRecord }
            return .committed(verified)
        case .rejected(let reason): return .rejected(reason)
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    func resolveHistory(_ ref: CommitRequestRef) throws -> CommitOutcome<BusinessHistoryApplied>? {
        guard ref.library == scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try validate(db)
            return try historyResult(ref, in: db)
        }
    }

    private func historyResult(_ ref: CommitRequestRef, in db: Database) throws -> CommitOutcome<BusinessHistoryApplied>? {
        if let effect = try BusinessEffectLedger.read(ref, in: db, scope: scope), let command = effect.command {
            guard let commit = effect.commit else { throw TaskPersistenceError.corruptRecord }
            let value: BusinessHistoryApplied
            switch command.candidate.current {
            case .collection:
                guard let saved = try CollectionRequestRecord.read(ref, in: db, scope: scope), saved.commit == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                value = .init(command: command, event: effect.event(.collection(saved)), output: .collection(saved.output))
            case .occurrence, .taskDescription:
                guard let saved = try TaskRequestRecord.read(ref, in: db, scope: scope), saved.commitID == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                let output: BusinessHistoryOutput = command.candidate.current.document == nil ? .occurrence(saved.output) : .taskDescription(saved.output)
                value = .init(command: command, event: effect.event(.task(saved)), output: output)
            case .taskReminders:
                guard let saved = try TaskRequestRecord.read(ref, in: db, scope: scope), saved.commitID == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                value = .init(command: command, event: effect.event(.task(saved)), output: .taskReminders(saved.output))
            case .taskSchedule:
                guard let saved = try TaskRequestRecord.read(ref, in: db, scope: scope), saved.commitID == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                value = .init(command: command, event: effect.event(.task(saved)), output: .taskSchedule(saved.output))
            case .taskPriority:
                guard let saved = try TaskRequestRecord.read(ref, in: db, scope: scope), saved.commitID == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                value = .init(command: command, event: effect.event(.task(saved)), output: .taskPriority(saved.output))
            case .taskDefinition:
                guard let saved = try TaskDefinitionRequestRecord.read(ref, in: db, scope: scope), saved.commit == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                value = .init(command: command, event: effect.event(.taskDefinition(saved)), output: .taskDefinition(saved.output))
            case .recordContent:
                guard let saved = try RecordRequestRecord.read(ref, in: db, scope: scope), saved.commitID == commit else {
                    throw TaskPersistenceError.corruptRecord
                }
                value = .init(command: command, event: effect.event(.record(saved)), output: .recordContent(saved.output))
            }
            return .alreadyCommitted(.init(request: ref, commit: commit, output: value))
        }
        if try LocalRequestLedger.kind(ref, in: db) != nil { return .rejected(.requestIdentityMismatch) }
        return nil
    }

    private func transaction<Value>(_ reference: CommitRequestRef, mapsTaskErrors: Bool = false,
                                    _ apply: (Database, BusinessHistoryProjection) throws -> CommitOutcome<Value>) throws -> CommitOutcome<Value> {
        return try queue.writeWithoutTransaction { db in
            audit.invalidate(); var attempted = false, stamp: WriteAuditStamp?, result: CommitOutcome<Value>?
            do {
                try db.inTransaction(.immediate) {
                    try WriteAuditStamp.validateNamespace(db)
                    result = try TaskStoreSchema.withValidatedHistory(db, scope: scope) { history in
                        audit.didFullAudit()
                        return try apply(db, history)
                    }
                    try validate(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); attempted = true; return .commit
                }
                audit.committed(stamp); return result!
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(reference) }
                if let failure = error as? LifecycleEffectFailure { return .rejected(failure.rejection) }
                if error is HistoryReferenceFailure { return .rejected(.referenceUnavailable) }
                if let error = error as? CollectionValidation {
                    switch error {
                    case .missingCollection, .deletedCollection, .staleRevision, .duplicateIdentity: return .rejected(.expectedStateMismatch)
                    default: return .rejected(.invalidInput)
                    }
                }
                if mapsTaskErrors, let rejection = store.aggregateRejection(error) { return .rejected(rejection) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }
    private func apply(_ request: LocalCollectionRequest, history: BusinessHistoryCommand? = nil,
                       in db: Database) throws -> CommitOutcome<ManualCollectionSnapshot> {
        if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .collection { return .rejected(.requestIdentityMismatch) }
        if let old = try CollectionRequestRecord.read(request.reference, in: db, scope: scope) {
            let prior = try BusinessEffectLedger.read(request.reference, in: db, scope: scope)
            return try prior?.command == history && CollectionSnapshotCoding.encode(old.request) == CollectionSnapshotCoding.encode(request)
                ? old.outcome : .rejected(.requestIdentityMismatch)
        }
        _ = try LifecycleEffect.collection(request.mutation)
        if let reason = try FileImportCollectionReservation.rejection(for: request, in: db, scope: scope) {
            return .rejected(reason)
        }
        let object = request.mutation.target
        if case .create = request.mutation {
            if try LocalRequestLedger.clipboardRecordReserves(object, in: db) || FileImportBatchJournal.reservesMember(object, in: db) ||
                Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND object=?",
                    arguments: [scope.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil {
                return .rejected(.requestIdentityMismatch)
            }
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM objects WHERE library=? AND object=?",
                arguments: [scope.library.rawValue.uuidString, object.object.rawValue.uuidString]) == nil else { throw CollectionValidation.duplicateIdentity }
        }
        let baseline = try CollectionStoreValidation.read(object, in: db, scope: scope)
        let change = try CollectionPreparation.apply(request.mutation, current: baseline)
        try CollectionStoreValidation.validateTargets(change.snapshot, in: db, scope: scope)
        let prior = Dictionary(uniqueKeysWithValues: (baseline?.members ?? []).map { ($0.id, $0.target) })
        for member in change.snapshot.members where prior[member.id] != member.target {
            if case .task(let target) = member.target, try store.taskIsRecycled(target, in: db) {
                throw CollectionValidation.invalidMutation
            }
            if case .record(let target) = member.target, try store.recordIsRecycled(target, in: db) {
                throw CollectionValidation.invalidMutation
            }
            if case .resource(let target) = member.target, try store.activeResource(target.object, in: db) == nil {
                throw CollectionValidation.invalidMutation
            }
        }
        if change.changed {
            // 已发布修订再次成为当前值会让过期的预期修订重新匹配。
            guard try !CollectionRequestRecord.hasCommittedRevision(change.snapshot.reference, in: db) else {
                throw CollectionValidation.invalidMutation
            }
            try save(change.snapshot, replacing: baseline, in: db)
        }
        let record = try CollectionRequestRecord(request: request, baseline: baseline, change: change)
        try record.insert(in: db, history: history)
        guard let stored = try CollectionRequestRecord.read(request.reference, in: db, scope: scope),
              try CollectionSnapshotCoding.encode(stored.request) == CollectionSnapshotCoding.encode(request),
              stored.baseline == baseline, stored.output == record.output, stored.commit == record.commit,
              try CollectionStoreValidation.read(object, in: db, scope: scope) == change.snapshot else {
            throw TaskPersistenceError.corruptRecord
        }
        if let commit = record.commit { return .committed(.init(request: request.reference, commit: commit, output: record.output)) }
        return record.outcome
    }
    private func save(_ value: ManualCollectionSnapshot, replacing old: ManualCollectionSnapshot?, in db: Database) throws {
        let library = scope.library.rawValue.uuidString, object = value.reference.object.object.rawValue.uuidString
        if let old {
            try db.execute(sql: "UPDATE collections SET revision=?,deleted=?,payload=? WHERE library=? AND object=? AND revision=?",
                arguments: [value.reference.revision.rawValue.uuidString, value.isDeleted ? 1 : 0, try CollectionSnapshotCoding.encode(value),
                    library, object, old.reference.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw CollectionValidation.staleRevision }
        } else {
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'collection')", arguments: [library, object])
            try db.execute(sql: "INSERT INTO collections(library,object,revision,deleted,payload) VALUES (?,?,?,?,?)",
                arguments: [library, object, value.reference.revision.rawValue.uuidString, value.isDeleted ? 1 : 0, try CollectionSnapshotCoding.encode(value)])
        }
        try db.execute(sql: "DELETE FROM collection_members WHERE library=? AND collection=?", arguments: [library, object])
        for (index, member) in value.members.enumerated() {
            try db.execute(sql: """
                INSERT INTO collection_members(library,collection,member,ordinal,target_kind,target_object,target_version) VALUES (?,?,?,?,?,?,?)
                """,
                arguments: [library, object, member.id.rawValue.uuidString, index, CollectionStoreValidation.kind(member.target),
                    member.target.object.object.rawValue.uuidString, CollectionStoreValidation.version(member.target)])
        }
    }
    private func validate(_ db: Database) throws { try WriteAuditStamp.validateNamespace(db); try TaskStoreSchema.validateExisting(db, scope: scope) }
}

extension TemporaryTaskStore: BusinessHistoryPersistencePort {
    public func readBusinessHistory() throws -> BusinessHistorySnapshot { try collectionStore.history() }
    public func commitBusinessHistory(_ command: BusinessHistoryCommand) throws -> CommitOutcome<BusinessHistoryApplied> {
        try collectionStore.commitHistory(command)
    }
    public func resolveBusinessHistory(_ request: CommitRequestRef) throws -> CommitOutcome<BusinessHistoryApplied>? {
        try collectionStore.resolveHistory(request)
    }
}

extension TemporaryTaskStore: CollectionPersistencePort {
    public func readCollection(_ reference: ObjectRef) throws -> ManualCollectionSnapshot? { try collectionStore.read(reference) }
    public func readCollectionTarget(_ target: CollectionTargetLookup) throws -> ManualCollectionSnapshot { try collectionStore.target(target) }
    public func listCollections(limit: Int, after: ObjectID? = nil) throws -> CollectionPage { try collectionStore.page(limit, after: after) }
    public func listRecycledCollections(limit: Int, after: ObjectID? = nil) throws -> CollectionPage {
        try collectionStore.page(limit, after: after, deleted: true)
    }
    public func readCollectionRestoreTarget(_ target: CollectionTargetLookup) throws -> ManualCollectionSnapshot {
        try collectionStore.target(target, restoring: true)
    }
    public func verifyCollectionRestorations(_ checks: [CollectionRestorationCheck]) throws -> [CollectionRestorationVerification] {
        try collectionStore.verifyRestorations(checks)
    }
    public func commitCollection(_ request: LocalCollectionRequest) throws -> CommitOutcome<ManualCollectionSnapshot> { try collectionStore.commit(request) }
    public func resolveCollection(_ reference: CommitRequestRef) throws -> CommitOutcome<ManualCollectionSnapshot>? { try collectionStore.resolve(reference) }
    public func readCollectionResult(_ reference: CommitRequestRef) throws -> CollectionStoredResult? { try collectionStore.result(reference) }
}

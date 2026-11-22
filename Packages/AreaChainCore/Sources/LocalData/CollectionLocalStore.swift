import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

final class CollectionLocalStore: Sendable {
    let queue: DatabaseQueue
    let scope: LibraryScope
    let audit: WriteAuditState
    init(queue: DatabaseQueue, scope: LibraryScope, audit: WriteAuditState) { self.queue = queue; self.scope = scope; self.audit = audit }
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

    func verifiesRestoration(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot) throws -> Bool {
        try scope.validate(tombstone.reference.object)
        try scope.validate(current.reference.object)
        guard tombstone.isDeleted, !current.isDeleted, tombstone.reference.object == current.reference.object else { return false }
        return try queue.read { db in
            try validate(db)
            let object = current.reference.object
            guard try CollectionStoreValidation.read(object, in: db, scope: scope) == current else { return false }
            let history = try CollectionRequestRecord.committed(for: object, in: db, scope: scope)
            return CollectionRestorationLineage.proves(from: tombstone, to: current, history: history)
        }
    }
    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<ManualCollectionSnapshot>? {
        guard ref.library == scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .collection { return .rejected(.requestIdentityMismatch) }
            return try CollectionRequestRecord.read(ref, in: db, scope: scope)?.outcome
        }
    }
    func result(_ ref: CommitRequestRef) throws -> CollectionStoredResult? {
        guard ref.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .collection { throw CollectionValidation.requestIdentityMismatch }
            return try CollectionRequestRecord.read(ref, in: db, scope: scope)?.result
        }
    }
    func commit(_ request: LocalCollectionRequest) throws -> CommitOutcome<ManualCollectionSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.library == scope.library else { return .rejected(.scopeMismatch) }
        return try queue.writeWithoutTransaction { db in
            audit.invalidate(); var attempted = false, stamp: WriteAuditStamp?, result: CommitOutcome<ManualCollectionSnapshot>?
            do {
                try db.inTransaction(.immediate) {
                    try validate(db); audit.didFullAudit()
                    result = try apply(request, in: db)
                    try validate(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); attempted = true; return .commit
                }
                audit.committed(stamp); return result!
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                if let error = error as? CollectionValidation {
                    switch error {
                    case .missingCollection, .deletedCollection, .staleRevision, .duplicateIdentity: return .rejected(.expectedStateMismatch)
                    default: return .rejected(.invalidInput)
                    }
                }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }
    private func apply(_ request: LocalCollectionRequest, in db: Database) throws -> CommitOutcome<ManualCollectionSnapshot> {
        if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .collection { return .rejected(.requestIdentityMismatch) }
        if let old = try CollectionRequestRecord.read(request.reference, in: db, scope: scope) {
            return try CollectionSnapshotCoding.encode(old.request) == CollectionSnapshotCoding.encode(request)
                ? old.outcome : .rejected(.requestIdentityMismatch)
        }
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
        if change.changed {
            // 已发布修订再次成为当前值会让过期的预期修订重新匹配。
            guard try !CollectionRequestRecord.hasCommittedRevision(change.snapshot.reference, in: db) else {
                throw CollectionValidation.invalidMutation
            }
            try save(change.snapshot, replacing: baseline, in: db)
        }
        let record = try CollectionRequestRecord(request: request, baseline: baseline, change: change)
        try record.insert(in: db)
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
    public func verifiesCollectionRestoration(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot) throws -> Bool {
        try collectionStore.verifiesRestoration(from: tombstone, to: current)
    }
    public func commitCollection(_ request: LocalCollectionRequest) throws -> CommitOutcome<ManualCollectionSnapshot> { try collectionStore.commit(request) }
    public func resolveCollection(_ reference: CommitRequestRef) throws -> CommitOutcome<ManualCollectionSnapshot>? { try collectionStore.resolve(reference) }
    public func readCollectionResult(_ reference: CommitRequestRef) throws -> CollectionStoredResult? { try collectionStore.result(reference) }
}

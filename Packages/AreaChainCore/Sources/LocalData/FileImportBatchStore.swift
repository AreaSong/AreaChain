import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 只固定有序文件导入的header事务；每项发布复用原ResourcePort。
final class FileImportBatchStore: Sendable {
    let queue: DatabaseQueue
    let scope: LibraryScope
    let audit: WriteAuditState
    let bytes: ResourceByteStore
    let outputs: ResourceOutputJournalStore
    init(queue: DatabaseQueue, scope: LibraryScope, audit: WriteAuditState, bytes: ResourceByteStore, outputs: ResourceOutputJournalStore) {
        self.queue = queue; self.scope = scope; self.audit = audit; self.bytes = bytes; self.outputs = outputs
    }
    func prepare(_ input: FileImportBatchInput) throws -> FileImportBatchPreparation {
        guard input.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        do {
            return try queue.writeWithoutTransaction { db in
                audit.invalidate(); var value: FileImportBatchSnapshot?, stamp: WriteAuditStamp?, attempted = false
                do {
                    try db.inTransaction(.immediate) {
                        try validate(db); audit.didFullAudit()
                        if try input.collectionRequest == nil || FileImportBatchJournal.read(input.reference, in: db, scope: scope) == nil {
                            for member in input.members {
                                _ = try bytes.hasStage(member.resource.content, request: member.request.reference)
                            }
                        }
                        value = try FileImportBatchJournal.prepare(input, in: db, scope: scope)
                        try validate(db); audit.didFullAudit()
                        stamp = try WriteAuditStamp.capture(db); attempted = true; return .commit
                    }
                    audit.committed(stamp); return .prepared(value!)
                } catch {
                    audit.invalidate()
                    if attempted || db.isInsideTransaction { return .indeterminate(input.reference) }
                    throw error
                }
            }
        } catch is OutputJournalMismatch { return .rejected(.requestIdentityMismatch) }
        catch ResourceValidation.invalidVersion { return .rejected(.requestIdentityMismatch) }
        catch ResourceValidation.corruptBytes { return .rejected(.requestIdentityMismatch) }
        catch { throw TemporaryTaskStore.mapped(error) }
    }
    func read(_ ref: FileImportBatchRef) throws -> FileImportBatchSnapshot? {
        guard ref.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db); return try FileImportBatchJournal.read(ref, in: db, scope: scope)?.snapshot(in: db, scope: scope)
        }
    }
    func page(_ limit: Int, after: UUID?) throws -> FileImportBatchPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM file_import_batches WHERE library=? AND batch>? ORDER BY batch LIMIT ?",
                arguments: [scope.library.rawValue.uuidString, after?.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try FileImportBatchJournal(row: $0, scope: scope).snapshot(in: db, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.input.reference.batch : nil)
        }
    }
    func prepareMember(_ ref: FileImportBatchRef, id: UUID, source: (any ResourceByteSource)?) throws -> FileImportMemberPreparation {
        guard let row = try read(ref), let item = row.items.first(where: { $0.member.id == id }) else { return .rejected(.unavailable) }
        if let outcome = item.outcome { return .published(outcome) }
        let member = item.member
        let allowed = try queue.read { db in
            try validate(db)
            return try FileImportBatchJournal.read(ref, in: db, scope: scope)?.permits(member, in: db, scope: scope) == true
        }
        guard allowed else { return .rejected(.expectedStateMismatch) }
        if let saved = try outputs.read(member.request.reference) {
            guard saved.input == .fileImport(member) else { return .rejected(.requestIdentityMismatch) }
            try bytes.validateStage(member.resource.content, request: member.request.reference); return .ready(member.request)
        }
        let retained = try bytes.hasStage(member.resource.content, request: member.request.reference)
        let available: (any ResourceByteSource)? = retained ? try bytes.openVersion(member.resource.content).source : source
        guard let available else { return .needsSource }
        switch try outputs.prepare(.fileImport(member), source: available) {
        case .prepared(let record): return .ready(record.request)
        case .indeterminate(let ref): return .indeterminate(ref)
        case .rejected(let reason): return .rejected(reason)
        }
    }
    func request(_ ref: FileImportBatchRef, id: UUID) throws -> LocalResourceRequest? {
        guard let row = try read(ref), let member = row.input.members.first(where: { $0.id == id }) else { return nil }
        return member.request
    }
    private func validate(_ db: Database) throws {
        try WriteAuditStamp.validateNamespace(db); try TaskStoreSchema.validateExisting(db, scope: scope)
    }
}

extension TemporaryTaskStore: FileImportBatchPort {
    public func prepareFileImportBatch(_ input: FileImportBatchInput) throws -> FileImportBatchPreparation { try fileBatchStore.prepare(input) }
    public func readFileImportBatch(_ ref: FileImportBatchRef) throws -> FileImportBatchSnapshot? { try fileBatchStore.read(ref) }
    public func listFileImportBatches(limit: Int, after: UUID? = nil) throws -> FileImportBatchPage { try fileBatchStore.page(limit, after: after) }
    public func prepareFileImportMember(_ ref: FileImportBatchRef, member: UUID,
                                        source: (any ResourceByteSource)?) throws -> FileImportMemberPreparation {
        try fileBatchStore.prepareMember(ref, id: member, source: source)
    }
    public func publishFileImportMember(_ ref: FileImportBatchRef, member: UUID) throws -> CommitOutcome<ResourceSnapshot> {
        guard let request = try fileBatchStore.request(ref, id: member) else { return .rejected(.unavailable) }
        guard case .ready = try fileBatchStore.prepareMember(ref, id: member, source: nil) else {
            return try resolveFileImportMember(ref, member: member) ?? .rejected(.expectedStateMismatch)
        }
        return try commitResource(request)
    }
    public func resolveFileImportMember(_ ref: FileImportBatchRef, member: UUID) throws -> CommitOutcome<ResourceSnapshot>? {
        guard let row = try readFileImportBatch(ref), let item = row.items.first(where: { $0.member.id == member }) else { return nil }
        return item.outcome
    }
    public func publishFileImportCollection(_ ref: FileImportBatchRef) throws -> CommitOutcome<ManualCollectionSnapshot> {
        guard let request = try readFileImportBatch(ref)?.input.collectionRequest else { return .rejected(.unavailable) }
        return try commitCollection(request)
    }
}

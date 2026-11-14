import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 仅同一受控连接的捕获成果journal；发布使用另一个固定资源入口，不嵌套事务或重拍。
final class CapturedImportStore: Sendable {
    private let queue: DatabaseQueue
    private let scope: LibraryScope
    private let audit: WriteAuditState
    private let bytes: ResourceByteStore
    init(queue: DatabaseQueue, scope: LibraryScope, audit: WriteAuditState, bytes: ResourceByteStore) {
        self.queue = queue; self.scope = scope; self.audit = audit; self.bytes = bytes
    }
    func prepare(_ input: CapturedImportInput, source: any ResourceByteSource) throws -> CapturedImportPreparation {
        guard input.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        let encoded = try CaptureJournalCoding.encode(input)
        let existing: CapturedImportPreparation? = try queue.read { db in
            try validate(db)
            if let previous = try CaptureJournalRecord.read(input.reference, in: db, scope: scope) {
                guard try CaptureJournalCoding.encode(previous.input) == encoded else { return .rejected(.requestIdentityMismatch) }
                try bytes.validateStage(previous.content, request: input.reference)
                return try .prepared(previous.snapshot(in: db, scope: scope))
            }
            if let kind = try LocalRequestLedger.kind(input.reference, in: db), kind != .resource { return .rejected(.requestIdentityMismatch) }
            return nil
        }
        if let existing { return existing }
        let content = try bytes.stage(.init(request: input.reference, version: input.version, filename: input.filename,
            mediaType: input.mediaType, source: source, capture: input.capture))
        let proposed = try CaptureJournalRecord(input: input, content: content)
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: CapturedImportSnapshot?, stamp: WriteAuditStamp?
            var attempted = false
            do {
                try db.inTransaction(.immediate) {
                    try validate(db); audit.didFullAudit()
                    if let kind = try LocalRequestLedger.kind(input.reference, in: db) {
                        guard kind == .resource, let recorded = try ResourceRequestRecord.read(input.reference, in: db, scope: scope),
                              try ResourceSnapshotCoding.encode(recorded.request) == ResourceSnapshotCoding.encode(proposed.request) else {
                            throw CapturePreparationMismatch()
                        }
                    }
                    if let previous = try CaptureJournalRecord.read(input.reference, in: db, scope: scope) {
                        guard try CaptureJournalCoding.encode(previous.input) == encoded,
                              try ResourceSnapshotCoding.encode(previous.request) == ResourceSnapshotCoding.encode(proposed.request) else {
                            throw CapturePreparationMismatch()
                        }
                    } else {
                        try bytes.validateStage(content, request: input.reference)
                        try proposed.insert(in: db)
                    }
                    try validate(db); audit.didFullAudit()
                    guard let saved = try CaptureJournalRecord.read(input.reference, in: db, scope: scope),
                          try ResourceSnapshotCoding.encode(saved.request) == ResourceSnapshotCoding.encode(proposed.request) else {
                        throw TaskPersistenceError.corruptRecord
                    }
                    result = try saved.snapshot(in: db, scope: scope); stamp = try WriteAuditStamp.capture(db); attempted = true; return .commit
                }
                audit.committed(stamp); return .prepared(result!)
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(input.reference) }
                if error is CapturePreparationMismatch { return .rejected(.requestIdentityMismatch) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }
    func read(_ reference: CommitRequestRef) throws -> CapturedImportSnapshot? {
        try qualify(reference)
        return try queue.read { db in
            try validate(db); return try CaptureJournalRecord.read(reference, in: db, scope: scope)?.snapshot(in: db, scope: scope)
        }
    }
    func page(limit: Int, after: CommitRequestRef?) throws -> CapturedImportPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after { try qualify(after) }
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM captured_imports WHERE library=? AND (invocation>? OR (invocation=? AND request>?))
                ORDER BY invocation,request LIMIT ?
                """, arguments: [scope.library.rawValue.uuidString, after?.invocation.rawValue.uuidString ?? "",
                    after?.invocation.rawValue.uuidString ?? "", after?.request.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try CaptureJournalRecord(row: $0, scope: scope).snapshot(in: db, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.reference : nil)
        }
    }
    func open(_ reference: CommitRequestRef) throws -> ResourceVersionRead {
        try qualify(reference)
        return try queue.read { db in
            try validate(db)
            guard let record = try CaptureJournalRecord.read(reference, in: db, scope: scope) else { throw ResourceValidation.missingBytes }
            return try bytes.openVersion(record.content)
        }
    }
    private func qualify(_ reference: CommitRequestRef) throws {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
    }
    private func validate(_ db: Database) throws {
        try WriteAuditStamp.validateNamespace(db); try TaskStoreSchema.validateExisting(db, scope: scope)
    }
}
private struct CapturePreparationMismatch: Error {}

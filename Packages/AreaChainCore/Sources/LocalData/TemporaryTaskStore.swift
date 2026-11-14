import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

private struct ValidatedRejection: Error { let reason: TaskPersistenceError }

/// 只接受已有的独立临时目录；不是生产路径、访问控制或通用数据库装配入口。
public final class TemporaryTaskStore: TaskPersistencePort, DocumentPersistencePort, Sendable {
    public enum JournalMode: String, Sendable { case wal = "wal", rollbackDelete = "delete" }
    private let ownedQueue: DatabaseQueue
    private let audit = WriteAuditState()
    // 测试借用可触达 native 句柄；一次借出后不能再证明连接只有固定 SQL。
    var queue: DatabaseQueue {
        audit.exposeConnection()
        return ownedQueue
    }
    var auditSnapshot: WriteAuditSnapshot { audit.snapshot }
    let scope: LibraryScope

    public convenience init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope,
                            busyTimeout: TimeInterval = 0.2, journal: JournalMode = .wal) throws {
        try self.init(temporaryRoot: temporaryRoot, filename: filename, scope: scope,
                      busyTimeout: busyTimeout, journal: journal, auditTrace: nil)
    }

    init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope,
         busyTimeout: TimeInterval = 0.2, journal: JournalMode = .wal, auditTrace: SQLAuditTrace?) throws {
        let url = try Self.location(root: temporaryRoot, filename: filename)
        guard busyTimeout.isFinite, busyTimeout >= 0 else { throw TaskPersistenceError.invalidLocation }
        self.scope = scope
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.journalMode = journal == .wal ? .wal : .default
        configuration.busyMode = .timeout(busyTimeout)
        configuration.publicStatementArguments = false
        if let auditTrace {
            configuration.prepareDatabase { db in
                db.trace { if case .statement(let statement) = $0 { auditTrace.record(statement.sql, role: .writer) } }
            }
        }
        var admissionAudits = 0
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                var readOnly = Configuration()
                readOnly.readonly = true
                readOnly.publicStatementArguments = false
                if let auditTrace {
                    readOnly.prepareDatabase { db in
                        db.trace { if case .statement(let statement) = $0 { auditTrace.record(statement.sql, role: .readOnlyAdmission) } }
                    }
                }
                let probe = try DatabaseQueue(path: url.path, configuration: readOnly)
                defer { try? probe.close() }
                try probe.read { try TaskStoreSchema.validateExisting($0, scope: scope) }
                admissionAudits += 1
                guard try probe.read({ try String.fetchOne($0, sql: "PRAGMA journal_mode") }) == journal.rawValue else {
                    throw TaskPersistenceError.unsupportedStore
                }
            }
            ownedQueue = try DatabaseQueue(path: url.path, configuration: configuration)
            if journal == .rollbackDelete {
                try ownedQueue.writeWithoutTransaction {
                    guard try String.fetchOne($0, sql: "PRAGMA journal_mode=DELETE") == "delete" else { throw TaskPersistenceError.unsupportedStore }
                }
            }
            // GRDB 开启 WAL 时会先设置 NORMAL，必须在该初始化完成后恢复本候选声明的 FULL。
            try ownedQueue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA synchronous = FULL") }
            audit.didAdmissionAudits(admissionAudits)
            try ownedQueue.writeWithoutTransaction { db in
                var stamp: WriteAuditStamp?
                do {
                    try db.inTransaction(.immediate) {
                        try TaskStoreSchema.prepare(db, scope: scope)
                        audit.didInitialAudit()
                        stamp = try WriteAuditStamp.capture(db)
                        return .commit
                    }
                    // writer 自己完成验证；不能把只读准入连接的 data_version 转作资格。
                    audit.configure(stamp!)
                    audit.committed(stamp)
                } catch { audit.invalidate(); throw error }
            }
        } catch { throw Self.mapped(error) }
    }

    package func readConnectionSettings() throws -> TemporaryConnectionSettings {
        do {
            return try ownedQueue.writeWithoutTransaction { db in
                guard let busy = try Int.fetchOne(db, sql: "PRAGMA busy_timeout"),
                      let journal = try String.fetchOne(db, sql: "PRAGMA journal_mode"),
                      let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous"),
                      let foreignKeys = try Int.fetchOne(db, sql: "PRAGMA foreign_keys") else { throw TaskPersistenceError.unavailable }
                return .init(busyMilliseconds: busy, journal: journal, synchronous: synchronous, foreignKeys: foreignKeys == 1)
            }
        } catch { throw Self.mapped(error) }
    }

    public func close() throws {
        do { audit.close(); try ownedQueue.close() } catch { throw Self.mapped(error) }
    }

    public func createTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        try validate(definition.reference.object)
        try validate(occurrence.reference.task)
        guard occurrence.reference.task == definition.reference.object, occurrence.definitionRevision == definition.reference,
              occurrence.allowsSkipping == definition.allowsSkipping, occurrence.state == .pending, occurrence.facts.isEmpty,
              definition.availability == .active else { throw TaskPersistenceError.invalidOccurrence }
        _ = try TaskOccurrence(restoring: occurrence.snapshot)
        do {
            try controlledWrite(changes: 3...3, verify: { db, _ in
                guard try self.definition(definition.reference.object, in: db) == definition,
                      try self.occurrence(occurrence.reference, in: db) == occurrence else { throw TaskPersistenceError.corruptRecord }
            }) { db in
                try db.execute(sql: "INSERT INTO objects(library, object, kind) VALUES (?, ?, 'task')",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString])
                try db.execute(sql: "INSERT INTO tasks(library, object, revision, payload) VALUES (?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString,
                                definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(definition)])
                try db.execute(sql: "INSERT INTO occurrences(library, task, occurrence, revision, payload) VALUES (?, ?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, occurrence.reference.task.object.rawValue.uuidString,
                                occurrence.reference.occurrence.rawValue.uuidString, occurrence.revision.rawValue.uuidString,
                                TaskSnapshotCoding.encode(occurrence)])
            }
        } catch { throw Self.mapped(error) }
    }

    public func updateDefinition(_ replacement: TaskDefinition, expectedRevision: ObjectRevision) throws {
        try validate(replacement.reference.object)
        guard replacement.reference.revision != expectedRevision else { throw DomainValidation.unchangedRevision }
        do {
            try controlledWrite(changes: 1...1, verify: { db, _ in
                guard try self.definition(replacement.reference.object, in: db) == replacement else { throw TaskPersistenceError.corruptRecord }
                _ = try self.document(.init(object: replacement.reference.object, kind: .taskDescription), in: db)
            }) { db in
                let reference = replacement.reference.object
                guard let current = try definition(reference, in: db) else { throw ValidatedRejection(reason: .missingObject) }
                guard current.reference.revision == expectedRevision else { throw ValidatedRejection(reason: .staleRevision) }
                try db.execute(sql: "UPDATE tasks SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                    arguments: [replacement.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(replacement),
                                scope.library.rawValue.uuidString, reference.object.rawValue.uuidString, expectedRevision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
            }
        } catch { throw Self.mapped(error) }
    }

    public func applyOccurrence(_ reference: OccurrenceRef, command: OccurrenceCommand,
                                context: OccurrenceEditContext, fact: OccurrenceFactInput) throws -> OccurrenceMutation {
        try validate(reference.task)
        do {
            return try controlledWrite(changes: 0...1, verify: { db, result in
                guard try self.occurrence(reference, in: db) == result.occurrence else { throw TaskPersistenceError.corruptRecord }
            }) { db in
                guard let current = try occurrence(reference, in: db) else { throw ValidatedRejection(reason: .missingObject) }
                guard current.revision == context.expectedRevision else { throw ValidatedRejection(reason: .staleRevision) }
                let result = try current.applying(command, context: context, fact: fact)
                guard case .changed(let changed) = result else { return result }
                try db.execute(sql: """
                    UPDATE occurrences SET revision = ?, payload = ?
                    WHERE library = ? AND task = ? AND occurrence = ? AND revision = ?
                    """, arguments: [changed.revision.rawValue.uuidString, TaskSnapshotCoding.encode(changed),
                        reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString,
                        reference.occurrence.rawValue.uuidString, context.expectedRevision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
                return result
            }
        } catch { throw Self.mapped(error) }
    }

    public func createDocument(_ document: ContentDocument) throws {
        guard document.owner.kind != .record else { throw DocumentPersistenceError.metadataRequired }
        try validate(document.owner.object)
        do {
            try controlledWrite(changes: document.owner.kind == .record ? 2...2 : 1...1, verify: { db, _ in
                guard try self.document(document.owner, in: db) == document else { throw TaskPersistenceError.corruptRecord }
            }) { db in
                let owner = document.owner
                try validateDocumentOwner(owner, in: db)
                if owner.kind == .record {
                    try db.execute(sql: "INSERT INTO objects(library, object, kind) VALUES (?, ?, 'record')",
                        arguments: [scope.library.rawValue.uuidString, owner.object.object.rawValue.uuidString])
                }
                try db.execute(sql: """
                    INSERT INTO documents(library, object, kind, object_kind, task, revision, payload) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [scope.library.rawValue.uuidString, owner.object.object.rawValue.uuidString, documentKind(owner),
                        owner.kind == .record ? "record" : "task", owner.kind == .record ? nil : owner.object.object.rawValue.uuidString,
                        document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(document)])
            }
        } catch { throw documentError(error) }
    }

    public func applyDocument(_ edits: [DocumentEdit], context: DocumentEditContext) throws -> DocumentMutation {
        guard context.owner.kind != .record else { throw DocumentPersistenceError.metadataRequired }
        try validate(context.owner.object)
        do {
            return try controlledWrite(changes: 0...1, verify: { db, result in
                guard try self.document(context.owner, in: db) == result.document else { throw TaskPersistenceError.corruptRecord }
            }) { db in
                guard let current = try document(context.owner, in: db) else { throw ValidatedRejection(reason: .missingObject) }
                guard current.revision == context.expectedRevision else { throw ValidatedRejection(reason: .staleRevision) }
                let mutation = try current.applying(edits, context: context)
                guard case .changed(let changed) = mutation else { return mutation }
                try db.execute(sql: "UPDATE documents SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                    arguments: [changed.document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(changed.document),
                        scope.library.rawValue.uuidString, context.owner.object.object.rawValue.uuidString, context.expectedRevision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
                return mutation
            }
        } catch { throw documentError(error) }
    }

    private func documentError(_ error: Error) -> Error {
        if Self.mapped(error) as? TaskPersistenceError == .invalidOccurrence { return DocumentPersistenceError.invalidDocument }
        return Self.mapped(error)
    }
    public func readDefinition(_ reference: ObjectRef) throws -> TaskDefinition? {
        try validate(reference)
        do { return try ownedQueue.read { db in
            try WriteAuditStamp.validateNamespace(db)
            try TaskStoreSchema.validateRootKeys(db, scope: scope)
            return try definition(reference, in: db)
        } }
        catch { throw Self.mapped(error) }
    }

    public func readOccurrence(_ reference: OccurrenceRef) throws -> TaskOccurrence? {
        try validate(reference.task)
        do { return try ownedQueue.read { db in
            try WriteAuditStamp.validateNamespace(db)
            try TaskStoreSchema.validateRootKeys(db, scope: scope)
            return try occurrence(reference, in: db)
        } }
        catch { throw Self.mapped(error) }
    }

    public func readDocument(_ owner: DocumentOwner) throws -> ContentDocument? {
        try validate(owner.object)
        do { return try ownedQueue.read { db in
            try WriteAuditStamp.validateNamespace(db)
            try TaskStoreSchema.validateRootKeys(db, scope: scope)
            return try document(owner, in: db)
        } }
        catch { throw Self.mapped(error) }
    }

    private func controlledWrite<Value>(changes: ClosedRange<Int64>, verify: (Database, Value) throws -> Void,
                                        _ body: (Database) throws -> Value) throws -> Value {
        try ownedQueue.writeWithoutTransaction { db in
            var result: Value?
            var stamp: WriteAuditStamp?
            var rejection: TaskPersistenceError?
            do {
                try db.inTransaction(.immediate) {
                    let before = try WriteAuditStamp.capture(db)
                    if !audit.matches(before) { try fullAudit(db) }
                    do { result = try body(db) }
                    catch let refused as ValidatedRejection {
                        let after = try WriteAuditStamp.capture(db)
                        guard audit.allowsControlledPost(before), audit.allowsControlledPost(after), before == after else {
                            throw refused.reason
                        }
                        // 只有私有的 DML 前拒绝可以走空提交；同错误码的 SQL 后拒绝仍失效。
                        rejection = refused.reason
                        stamp = after
                        return .commit
                    }
                    let after = try WriteAuditStamp.capture(db)
                    if audit.allowsControlledPost(before), audit.allowsControlledPost(after),
                       before.externalVersion == after.externalVersion,
                       changes.contains(after.localChanges - before.localChanges) {
                        try verify(db, result!)
                        audit.didControlledPostCheck()
                    } else { try fullAudit(db) }
                    stamp = after
                    return .commit
                }
                audit.committed(stamp)
            } catch {
                audit.invalidate()
                throw error
            }
            // COMMIT 失败优先抛出真实错误；成功后的语义拒绝不进入失效 catch。
            if let rejection { throw rejection }
            return result!
        }
    }

    private func fullAudit(_ db: Database) throws {
        try TaskStoreSchema.validateRelations(db, scope: scope)
        audit.didFullAudit()
    }

    private static func location(root: URL, filename: String) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let actualRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let actualFile = actualRoot.appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        guard root.isFileURL, !filename.isEmpty, ![".", ".."].contains(filename),
              !filename.contains("/"), actualRoot.pathComponents.count > temporary.pathComponents.count,
              actualRoot.pathComponents.starts(with: temporary.pathComponents),
              actualFile.deletingLastPathComponent() == actualRoot,
              FileManager.default.fileExists(atPath: actualRoot.path, isDirectory: &directory), directory.boolValue else {
            throw TaskPersistenceError.invalidLocation
        }
        return actualFile
    }

    func validate(_ reference: ObjectRef) throws {
        guard scope.library == reference.library else { throw TaskPersistenceError.wrongLibrary }
    }

}

extension TemporaryTaskStore: TaskAggregatePersistencePort {
    public func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? {
        try validate(reference.task)
        do {
            return try ownedQueue.read { db in
                try validateAggregateRead(db)
                return try aggregate(reference, in: db)
            }
        } catch { throw Self.mapped(error) }
    }

    public func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot {
        try validateTargetScope(lookup)
        do {
            return try ownedQueue.read { db in
                try validateAggregateRead(db)
                return try targetAggregate(lookup, in: db)
            }
        } catch { throw Self.mapped(error) }
    }

    public func listTasks(limit: Int, after: OccurrenceRef? = nil) throws -> TaskAggregatePage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after { try validate(after.task) }
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db)
            return try taskPage(limit: limit, after: after, in: db)
        } } catch { throw Self.mapped(error) }
    }

    public func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? {
        guard request.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        do {
            return try ownedQueue.read { db in
                try validateAggregateRead(db)
                if let kind = try LocalRequestLedger.kind(request, in: db), kind != .task { return .rejected(.requestIdentityMismatch) }
                return try TaskRequestRecord.read(request, in: db, scope: scope)?.outcome
            }
        } catch { throw Self.mapped(error) }
    }

    public func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.task.library == scope.library else {
            return .rejected(.scopeMismatch)
        }
        let input = try TaskAggregateCoding.encode(request)
        // 聚合提交完整审计请求历史，不借用旧单对象固定行数的快速资格。
        return try ownedQueue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: CommitOutcome<TaskAggregateSnapshot>?
            var commitAttempted = false
            do {
                try db.inTransaction(.immediate) {
                    try validateAggregateRead(db)
                    if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .task {
                        result = .rejected(.requestIdentityMismatch)
                    } else if let stored = try TaskRequestRecord.read(request.reference, in: db, scope: scope) {
                        result = try TaskAggregateCoding.encode(stored.request) == input ? stored.outcome : .rejected(.requestIdentityMismatch)
                    } else {
                        result = try commitNew(request, in: db)
                    }
                    try validateAggregateRead(db)
                    commitAttempted = true
                    return .commit
                }
                guard let result else { throw TaskPersistenceError.unavailable }
                return result
            } catch {
                // COMMIT 报错时不猜测耐久结果；调用者按原身份 resolve，不能另建请求盲目重放。
                if commitAttempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                if let rejection = aggregateRejection(error) { return .rejected(rejection) }
                throw Self.mapped(error)
            }
        }
    }

}

extension TemporaryTaskStore: RecordPersistencePort, DocumentObjectPersistencePort {
    public func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot? {
        try validate(reference)
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try recordAggregate(reference, in: db)
        } } catch { throw Self.mapped(error) }
    }
    public func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try recordTarget(lookup, in: db)
        } } catch { throw Self.mapped(error) }
    }
    public func listRecords(limit: Int, after: RecordListCursor? = nil) throws -> RecordPage {
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try recordPage(limit: limit, after: after, in: db)
        } } catch { throw Self.mapped(error) }
    }
    public func resolveRecord(_ request: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        guard request.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db)
            if let kind = try LocalRequestLedger.kind(request, in: db), kind != .record { return .rejected(.requestIdentityMismatch) }
            return try RecordRequestRecord.read(request, in: db, scope: scope)?.outcome
        } } catch { throw Self.mapped(error) }
    }
    public func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.library == scope.library else { return .rejected(.scopeMismatch) }
        let input = try RecordSnapshotCoding.encode(request)
        return try ownedQueue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: CommitOutcome<RecordAggregateSnapshot>?
            var commitAttempted = false
            var stamp: WriteAuditStamp?
            do {
                try db.inTransaction(.immediate) {
                    try validateAggregateRead(db); audit.didFullAudit()
                    if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .record {
                        result = .rejected(.requestIdentityMismatch)
                    } else if let old = try RecordRequestRecord.read(request.reference, in: db, scope: scope) {
                        result = try RecordSnapshotCoding.encode(old.request) == input ? old.outcome : .rejected(.requestIdentityMismatch)
                    } else { result = try commitNewRecord(request, in: db) }
                    try validateAggregateRead(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); commitAttempted = true
                    return .commit
                }
                audit.committed(stamp)
                return result!
            } catch {
                audit.invalidate()
                if commitAttempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                if let rejection = aggregateRejection(error) { return .rejected(rejection) }
                throw documentError(error)
            }
        }
    }
    public func readObjectDocument(_ reference: ObjectRef) throws -> ObjectDocumentSnapshot? {
        try validate(reference)
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try objectDocument(reference, in: db)
        } } catch { throw Self.mapped(error) }
    }
    public func readLocation(_ target: ContentReference, position: BodyLocation.Position) throws -> LocatedDocumentSnapshot {
        try validate(target.object)
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try locatedDocument(target, position: position, in: db)
        } } catch { throw Self.mapped(error) }
    }
    public func readBacklinks(to reference: ObjectRef) throws -> [RelationRef] {
        try validate(reference)
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try currentBacklinks(to: reference, in: db)
        } } catch { throw Self.mapped(error) }
    }
}

extension TemporaryTaskStore: ContentSearchPort {
    public func search(_ request: ContentSearchRequest, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        guard request.query.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        guard !request.query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.query.localeIdentifier.isEmpty else { throw ContentSearchError.invalidQuery }
        guard request.budget.maxObjects >= 0, request.budget.maxMatches >= 0 else { throw ContentSearchError.invalidBudget }
        do { return try ownedQueue.read { db in
            try cancellation.check(); try WriteAuditStamp.validateNamespace(db)
            try TaskStoreSchema.validateExisting(db, scope: scope, cancellation: cancellation)
            return try searchSnapshot(request, cancellation: cancellation, in: db)
        } } catch ContentSearchError.cancelled { return .init(query: request.query, hits: [], status: .cancelled, scannedObjects: 0) }
        catch { throw Self.mapped(error) }
    }
    public func openSearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef,
                              location: ContentSearchLocation) throws -> ContentSearchOpened {
        guard snapshot.query.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        try validate(object)
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db); return try openedSearchHit(snapshot, object: object, location: location, in: db)
        } } catch { throw Self.mapped(error) }
    }
}

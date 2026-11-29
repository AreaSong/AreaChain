import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding
private struct ValidatedRejection: Error { let reason: TaskPersistenceError }
/// 公共临时初始化保留原位置准入，普通本地库通过独立装配复用同一存储。
public final class TemporaryTaskStore: TaskPersistencePort, DocumentPersistencePort, Sendable {
    public enum JournalMode: String, Sendable { case wal = "wal", rollbackDelete = "delete" }
    private let ownedQueue: DatabaseQueue
    private let audit = WriteAuditState()
    private let resourceBytes: ResourceByteStore
    let ocrStore: OCRLocalStore
    private let resourceOutputs: ResourceOutputJournalStore
    private let releaseAfterClose: (@Sendable () -> Void)?
    var fileBatchStore: FileImportBatchStore { .init(queue: ownedQueue, scope: scope, audit: audit, bytes: resourceBytes, outputs: resourceOutputs) }
    var imageEditStore: ResourceOutputJournalStore { resourceOutputs }
    var collectionParentStore: CollectionParentStore { .init(store: self, queue: ownedQueue, audit: audit) }
    var collectionStore: CollectionLocalStore { .init(store: self, queue: ownedQueue, audit: audit) }
    var bookmarkOfflineStore: BookmarkOfflineLocalStore { .init(store: self, queue: ownedQueue, audit: audit, bytes: resourceBytes) }
    var bookmarkStore: BookmarkLocalStore { .init(queue: ownedQueue, scope: scope, audit: audit) }
    var parentStore: TaskParentStore { .init(queue: ownedQueue, scope: scope, audit: audit) }
    // 测试借用可触达 native 句柄；一次借出后不能再证明连接只有固定 SQL。
    var queue: DatabaseQueue {
        audit.exposeConnection()
        return ownedQueue
    }
    var auditSnapshot: WriteAuditSnapshot { audit.snapshot }
    let scope: LibraryScope
    let listReadConnection = UUID()
    var pipelineStore: PipelineRunStore { .init(store: self, queue: ownedQueue, audit: audit) }
    var taskCaptureStore: TaskCaptureStore { .init(store: self, queue: ownedQueue, audit: audit) }
    var taskRecurrenceStore: TaskRecurrenceStore { .init(store: self, queue: ownedQueue, audit: audit) }
    var taskDefinitionStore: TaskDefinitionStore { .init(store: self, queue: ownedQueue, audit: audit) }
    var recordRecyclingStore: RecordRecyclingStore { .init(store: self, queue: ownedQueue) }
    var tagStore: TagStore { .init(store: self, queue: ownedQueue, audit: audit) }
    convenience init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope,
                     busyTimeout: TimeInterval = 0.2, journal: JournalMode = .wal, auditTrace: SQLAuditTrace?) throws {
        let url = try TemporaryStoreOpening.location(root: temporaryRoot, filename: filename, scope: scope)
        guard busyTimeout.isFinite, busyTimeout >= 0 else { throw TaskPersistenceError.invalidLocation }
        try self.init(storeURL: url, scope: scope) {
            try TemporaryStoreOpening.open(url: url, scope: scope, busyTimeout: busyTimeout, journal: journal, audit: $0, auditTrace: auditTrace)
        }
    }
    init(storeURL: URL, scope: LibraryScope, managedRoot: ManagedStoreFile? = nil, releaseAfterClose: (@Sendable () -> Void)? = nil,
         open: (WriteAuditState) throws -> DatabaseQueue) throws {
        self.scope = scope
        self.releaseAfterClose = releaseAfterClose
        resourceBytes = .init(root: storeURL.appendingPathExtension("resources"), scope: scope, managedRoot: managedRoot)
        ownedQueue = try open(audit)
        ocrStore = .init(queue: ownedQueue, scope: scope, audit: audit)
        resourceOutputs = .init(queue: ownedQueue, scope: scope, audit: audit, bytes: resourceBytes)
    }
    package func readConnectionSettings() throws -> TemporaryConnectionSettings {
        do {
            return try ownedQueue.writeWithoutTransaction(Self.primitiveConnectionSettings)
        } catch { throw Self.mapped(error) }
    }
    public func close() throws {
        do { audit.close(); try ownedQueue.close(); releaseAfterClose?() } catch { throw Self.mapped(error) }
    }
    public func createTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        try validatePrimitiveTask(definition, occurrence: occurrence)
        do {
            try controlledWrite(changes: { _ in 7 }, verify: { db, _ in
                guard try self.definition(definition.reference.object, in: db) == definition,
                      try self.occurrence(occurrence.reference, in: db) == occurrence else { throw TaskPersistenceError.corruptRecord }
                try OccurrenceRevisionHistory.requireRecorded(occurrence, in: db)
            }) { db in
                try insertPrimitiveTask(definition, occurrence: occurrence, in: db)
            }
        } catch { throw Self.mapped(error) }
    }
    public func updateDefinition(_ replacement: TaskDefinition, expectedRevision: ObjectRevision) throws {
        try validate(replacement.reference.object)
        guard replacement.reference.revision != expectedRevision else { throw DomainValidation.unchangedRevision }
        do {
            try controlledWrite(changes: { _ in 4 }, verify: { db, _ in
                guard try self.definition(replacement.reference.object, in: db) == replacement else { throw TaskPersistenceError.corruptRecord }
                _ = try self.document(.init(object: replacement.reference.object, kind: .taskDescription), in: db)
            }) { db in
                let reference = replacement.reference.object
                guard let current = try definition(reference, in: db) else { throw ValidatedRejection(reason: .missingObject) }
                guard current.reference.revision == expectedRevision else { throw ValidatedRejection(reason: .staleRevision) }
                guard try TaskRecurrenceRows.currentRule(reference, in: db) == nil else { throw ValidatedRejection(reason: .invalidOccurrence) }
                if replacement.kind != .oneTime, try TaskParentStore.isLinked(reference, in: db) {
                    throw ValidatedRejection(reason: .invalidOccurrence)
                }
                try updatePrimitiveDefinition(replacement, expected: expectedRevision, in: db)
            }
        } catch { throw Self.mapped(error) }
    }
    public func applyOccurrence(_ reference: OccurrenceRef, command: OccurrenceCommand,
                                context: OccurrenceEditContext, fact: OccurrenceFactInput) throws -> OccurrenceMutation {
        try validate(reference.task)
        do {
            return try controlledWrite(changes: { if case .changed = $0 { 4 } else { 0 } }, verify: { db, result in
                guard try self.occurrence(reference, in: db) == result.occurrence else { throw TaskPersistenceError.corruptRecord }
                try OccurrenceRevisionHistory.requireRecorded(result.occurrence, in: db)
            }) { db in
                guard let current = try occurrence(reference, in: db) else { throw ValidatedRejection(reason: .missingObject) }
                guard current.recurrence == nil else { throw ValidatedRejection(reason: .invalidOccurrence) }
                guard current.revision == context.expectedRevision else { throw ValidatedRejection(reason: .staleRevision) }
                let result = try current.applying(command, context: context, fact: fact)
                guard case .changed(let changed) = result else { return result }
                try writePrimitiveOccurrence(changed, expected: context.expectedRevision, standalone: true, in: db)
                return result
            }
        } catch { throw Self.mapped(error) }
    }
    public func createDocument(_ document: ContentDocument) throws {
        guard document.owner.kind != .record else { throw DocumentPersistenceError.metadataRequired }
        guard document.owner.kind == .taskDescription else { throw DocumentPersistenceError.wrongOwnerKind }
        try validate(document.owner.object)
        do {
            try controlledWrite(changes: { _ in 4 }, verify: { db, _ in
                guard try self.document(document.owner, in: db) == document else { throw TaskPersistenceError.corruptRecord }
            }) { db in
                try insertPrimitiveDocument(document, in: db)
            }
        } catch { throw documentError(error) }
    }
    public func applyDocument(_ edits: [DocumentEdit], context: DocumentEditContext) throws -> DocumentMutation {
        guard context.owner.kind != .record else { throw DocumentPersistenceError.metadataRequired }
        guard context.owner.kind == .taskDescription else { throw DocumentPersistenceError.wrongOwnerKind }
        try validate(context.owner.object)
        do {
            return try controlledWrite(changes: { if case .changed = $0 { 4 } else { 0 } }, verify: { db, result in
                guard try self.document(context.owner, in: db) == result.document else { throw TaskPersistenceError.corruptRecord }
            }) { db in
                guard let current = try document(context.owner, in: db) else { throw ValidatedRejection(reason: .missingObject) }
                guard current.revision == context.expectedRevision else { throw ValidatedRejection(reason: .staleRevision) }
                let mutation = try current.applying(edits, context: context)
                guard case .changed(let changed) = mutation else { return mutation }
                try writePrimitiveDocument(changed.document, replacing: current, in: db)
                return mutation
            }
        } catch { throw documentError(error) }
    }
    private func documentError(_ error: Error) -> Error {
        if error is FixedDocumentReferenceFailure { return DocumentPersistenceError.invalidDocument }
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
            if owner.kind == .record { return try activeRecordAggregate(owner.object, in: db)?.document }
            return try document(owner, in: db)
        } }
        catch { throw Self.mapped(error) }
    }
    private func controlledWrite<Value>(changes: (Value) -> Int64, verify: (Database, Value) throws -> Void,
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
                       changes(result!) == after.localChanges - before.localChanges {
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
    public func listTasks(plannedOn query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor? = nil) throws -> TaskPlanDayPage {
        do { return try ownedQueue.read { try taskPlanDayPage(query, limit: limit, after: after, in: $0) } }
        catch { throw Self.mapped(error) }
    }
    public func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? {
        guard request.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        do {
            return try ownedQueue.read { db in
                try validateAggregateRead(db)
                if let kind = try LocalRequestLedger.kind(request, in: db), kind != .task { return .rejected(.requestIdentityMismatch) }
                return try resolveOrdinaryTask(request, in: db)
            }
        } catch { throw Self.mapped(error) }
    }
    public func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        if let rejection = ordinaryTaskRejection(request) { return .rejected(rejection) }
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
            try validateAggregateRead(db); return try activeRecordAggregate(reference, in: db)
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
    public func listRecords(on day: CivilDate, limit: Int, after: RecordDayListCursor? = nil) throws -> RecordDayPage {
        do { return try ownedQueue.read { try recordDayPage(day, limit: limit, after: after, in: $0) } } catch { throw Self.mapped(error) }
    }
    public func resolveRecord(_ request: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        guard request.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        do { return try ownedQueue.read { db in
            try validateAggregateRead(db)
            if let kind = try LocalRequestLedger.kind(request, in: db), kind != .record { return .rejected(.requestIdentityMismatch) }
            return try resolveOrdinaryRecord(request, in: db)
        } } catch { throw Self.mapped(error) }
    }
    public func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.library == scope.library else { return .rejected(.scopeMismatch) }
        guard let input = try encodeOrdinaryRecordRequest(request) else { return .rejected(.invalidInput) }
        return try ownedQueue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: CommitOutcome<RecordAggregateSnapshot>?
            var commitAttempted = false
            var stamp: WriteAuditStamp?
            do {
                try db.inTransaction(.immediate) {
                    try validateAggregateRead(db); audit.didFullAudit()
                    if try !LocalRequestLedger.acceptsRecord(request, in: db) {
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
            try validateAggregateRead(db); return try openedSearchHit(snapshot, object: object, location: location, bytes: resourceBytes, in: db)
        } } catch { throw Self.mapped(error) }
    }
}

extension TemporaryTaskStore: ResourcePersistencePort {
    public func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead { try openResourceVersion(reference, maximumByteCount: .max) }
    public func openResourceVersion(_ reference: ContentVersionRef, maximumByteCount: Int) throws -> ResourceVersionRead {
        try validate(reference.object)
        return try ownedQueue.read { db in
            try validateAggregateRead(db)
            guard let version = try resourceVersion(reference, in: db) else { throw ResourceValidation.versionUnavailable }
            return try resourceBytes.openVersion(version, maximumByteCount: maximumByteCount)
        }
    }
    public func readContentObject(_ reference: ContentReference, position: BodyLocation.Position) throws -> ContentObjectRead {
        try validate(reference.object)
        return try ownedQueue.read { db in
            try validateAggregateRead(db); return try contentObject(reference, position: position, bytes: resourceBytes, in: db)
        }
    }
    public func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion {
        let expected = try validateResourceStage(input.request, version: input.version); return try resourceBytes.stage(input, expected: expected)
    }
    public func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion {
        let expected = try validateResourceStage(input.request, version: input.version); return try resourceBytes.stage(input, expected: expected)
    }
    private func validateResourceStage(_ request: CommitRequestRef, version: ContentVersionRef) throws -> ResourceContentVersion? {
        try validate(version.object)
        guard request.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try ownedQueue.read { db in
            try validateAggregateRead(db)
            if let kind = try LocalRequestLedger.kind(request, in: db), kind != .resource { throw ResourceValidation.invalidVersion }
            guard try !BookmarkOfflineRows.assetReserved(request, in: db),
                  try FileImportReservations.allowsStage(request, version: version, in: db, scope: scope) else {
                throw ResourceValidation.invalidVersion
            }
            return try FileImportBatchJournal.member(request, in: db, scope: scope)?.resource.content
        }
    }
    public func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot? {
        try validate(reference)
        return try ownedQueue.read { db in try validateAggregateRead(db); return try resource(reference, in: db) }
    }
    public func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot {
        try ownedQueue.read { db in try validateAggregateRead(db); return try resourceTarget(lookup, in: db) }
    }
    public func listResources(limit: Int, after: ObjectID? = nil) throws -> ResourcePage {
        try ownedQueue.read { db in try validateAggregateRead(db); return try resourcePage(limit: limit, after: after, in: db) }
    }
    public func openResource(_ reference: ContentReference) throws -> ResourceRead {
        try validate(reference.object)
        return try ownedQueue.read { db in
            try validateAggregateRead(db)
            return try resourceRead(reference, bytes: resourceBytes, in: db)
        }
    }
    public func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try ownedQueue.read { db in
            try validateAggregateRead(db)
            if let kind = try LocalRequestLedger.kind(reference, in: db), kind != .resource { return .rejected(.requestIdentityMismatch) }
            return try ResourceRequestRecord.read(reference, in: db, scope: scope)?.outcome
        }
    }
    public func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.library == scope.library else { return .rejected(.scopeMismatch) }
        let input = try ResourceSnapshotCoding.encode(request)
        return try ownedQueue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: CommitOutcome<ResourceSnapshot>?, stamp: WriteAuditStamp?
            var commitAttempted = false
            do {
                try db.inTransaction(.immediate) {
                    try validateAggregateRead(db); audit.didFullAudit()
                    if try !LocalRequestLedger.acceptsResource(request, in: db) {
                        result = .rejected(.requestIdentityMismatch)
                    } else if let old = try ResourceRequestRecord.read(request.reference, in: db, scope: scope) {
                        result = try ResourceSnapshotCoding.encode(old.request) == input ? old.outcome : .rejected(.requestIdentityMismatch)
                    } else { result = try commitNewResource(request, bytes: resourceBytes, in: db) }
                    try validateAggregateRead(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); commitAttempted = true; return .commit
                }
                audit.committed(stamp); return result!
            } catch {
                audit.invalidate()
                if commitAttempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                if let rejection = aggregateRejection(error) { return .rejected(rejection) }
                throw Self.mapped(error)
            }
        }
    }
}
extension TemporaryTaskStore: CapturedImportPort {
    public func prepareCapturedImport(_ input: CapturedImportInput, bytes: any ResourceByteSource) throws -> CapturedImportPreparation {
        try resourceOutputs.prepareCapture(input, source: bytes)
    }
    public func readCapturedImport(_ reference: CommitRequestRef) throws -> CapturedImportSnapshot? { try resourceOutputs.readCapture(reference) }
    public func listCapturedImports(limit: Int, after: CommitRequestRef? = nil) throws -> CapturedImportPage {
        try resourceOutputs.capturePage(limit: limit, after: after)
    }
    public func openCapturedImport(_ reference: CommitRequestRef) throws -> ResourceVersionRead { try resourceOutputs.open(reference, purpose: "capture") }
    public func publishCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        guard let saved = try resourceOutputs.readCapture(reference) else { throw ResourceValidation.missingBytes }
        if let publication = saved.publication { return publication }; return try commitResource(saved.request)
    }
    public func resolveCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        try resourceOutputs.resolve(reference, purpose: "capture")
    }
}

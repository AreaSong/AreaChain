import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 捕获与图片编辑共用此固定journal事务；发布仍走原ResourcePort，不调用捕获器或渲染器。
final class ResourceOutputJournalStore: Sendable {
    private let queue: DatabaseQueue
    private let scope: LibraryScope
    private let audit: WriteAuditState
    private let bytes: ResourceByteStore
    init(queue: DatabaseQueue, scope: LibraryScope, audit: WriteAuditState, bytes: ResourceByteStore) {
        self.queue = queue; self.scope = scope; self.audit = audit; self.bytes = bytes
    }
    func prepare(_ input: ResourceOutputPreparationInput, source: any ResourceByteSource) throws -> OutputPreparation {
        guard input.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        let encoded = try ResourceOutputJournalRecord.encode(input)
        let existing: ResourceOutputJournalRecord? = try queue.read { db in
            try validate(db)
            return try ResourceOutputJournalRecord.read(input.reference, in: db, scope: scope)
        }
        if let existing {
            guard existing.input.purpose == input.purpose, try ResourceOutputJournalRecord.encode(existing.input) == encoded else {
                return .rejected(.requestIdentityMismatch)
            }
            try bytes.validateStage(existing.content, request: input.reference)
            return .prepared(existing)
        }
        let admissible: Bool
        do {
            admissible = try queue.read { db in
                try validate(db)
                try ResourceOutputJournalRecord.requireActiveSource(input, in: db, scope: scope)
                return try permitsOutput(input, in: db) && outputIsFree(input.version, in: db)
            }
        } catch ResourceValidation.unavailableLifecycle { return .rejected(.referenceUnavailable) }
        guard admissible else { return .rejected(.requestIdentityMismatch) }
        let expected: ResourceContentVersion?
        if case .fileImport(let member) = input { expected = member.resource.content } else { expected = nil }
        let content = try bytes.stage(.init(request: input.reference, version: input.version, filename: input.filename,
            mediaType: input.mediaType, source: source, capture: input.capture), expected: expected)
        let proposed = try ResourceOutputJournalRecord(input: input, content: content)
        do {
            let written = try auditedWrite { db in
                if let previous = try ResourceOutputJournalRecord.read(input.reference, in: db, scope: scope) {
                    guard previous.input.purpose == input.purpose, try ResourceOutputJournalRecord.encode(previous.input) == encoded,
                          try ResourceSnapshotCoding.encode(previous.request) == ResourceSnapshotCoding.encode(proposed.request) else {
                        throw OutputJournalMismatch()
                    }
                } else {
                    guard try permitsOutput(input, in: db), try outputIsFree(input.version, in: db) else {
                        throw OutputJournalMismatch()
                    }
                    try proposed.requireActiveSource(in: db, scope: scope)
                    try proposed.validateSource(in: db, scope: scope)
                    try bytes.validateStage(content, request: input.reference); try proposed.insert(in: db)
                }
                guard let saved = try ResourceOutputJournalRecord.read(input.reference, in: db, scope: scope),
                      try ResourceSnapshotCoding.encode(saved.request) == ResourceSnapshotCoding.encode(proposed.request) else {
                    throw TaskPersistenceError.corruptRecord
                }
                return saved
            }
            switch written {
            case .committed(let record): return .prepared(record)
            case .indeterminate: return .indeterminate(input.reference)
            }
        } catch {
            if error is OutputJournalMismatch { return .rejected(.requestIdentityMismatch) }
            if error as? ResourceValidation == .unavailableLifecycle { return .rejected(.referenceUnavailable) }
            throw TemporaryTaskStore.mapped(error)
        }
    }
    private func auditedWrite<Value>(_ operation: (Database) throws -> Value) throws -> AuditedJournalWrite<Value> {
        try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var result: Value?, stamp: WriteAuditStamp?, attempted = false
            do {
                try db.inTransaction(.immediate) {
                    try validate(db); audit.didFullAudit()
                    result = try operation(db)
                    try validate(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); attempted = true; return .commit
                }
                audit.committed(stamp); return .committed(result!)
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate }
                throw error
            }
        }
    }
    func read(_ reference: CommitRequestRef) throws -> ResourceOutputJournalRecord? {
        try qualify(reference)
        return try queue.read { db in
            try validate(db); return try ResourceOutputJournalRecord.read(reference, in: db, scope: scope)
        }
    }
    func read(output: ContentVersionRef) throws -> ResourceOutputJournalRecord? {
        guard output.object.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db); return try ResourceOutputJournalRecord.read(output: output, in: db, scope: scope)
        }
    }
    func page(purpose: String, limit: Int, after: CommitRequestRef?) throws -> [ResourceOutputJournalRecord] {
        guard (1...200).contains(limit), ["capture", "imageEdit"].contains(purpose) else { throw TaskAggregateError.invalidPageSize }
        if let after { try qualify(after) }
        return try queue.read { db in
            try validate(db)
            return try Row.fetchAll(db, sql: """
                SELECT * FROM resource_outputs WHERE library=? AND purpose=? AND (invocation>? OR (invocation=? AND request>?))
                ORDER BY invocation,request LIMIT ?
                """, arguments: [scope.library.rawValue.uuidString, purpose, after?.invocation.rawValue.uuidString ?? "",
                    after?.invocation.rawValue.uuidString ?? "", after?.request.rawValue.uuidString ?? "", limit + 1])
                .map { try ResourceOutputJournalRecord(row: $0, scope: scope) }
        }
    }
    func open(_ reference: CommitRequestRef, purpose: String) throws -> ResourceVersionRead {
        try qualify(reference)
        return try queue.read { db in
            try validate(db)
            guard let record = try ResourceOutputJournalRecord.read(reference, in: db, scope: scope),
                  record.input.purpose == purpose else { throw ResourceValidation.missingBytes }
            let checkSource = try record.publication(in: db, scope: scope) == nil
            if checkSource { try record.requireActiveSource(in: db, scope: scope) }
            let target = record.content.reference.object
            let current = try ResourceStoreValidation.currentMetadata(target, in: db, scope: scope)
            guard current?.isRecycled != true else { throw ResourceValidation.unavailableLifecycle }
            let witness = ResourceLifecycleWitness(object: target, revision: current?.lifecycleRevision)
            let read = try bytes.openVersion(record.content)
            return .init(content: read.content, source: LifecycleResourceSource(source: read.source) { [self] in
                try queue.read { db in
                    try TaskStoreSchema.validateScope(db, scope: scope)
                    if checkSource { try record.requireActiveSource(in: db, scope: scope) }
                    if try ResourceStoreValidation.currentMetadata(target, in: db, scope: scope) != nil {
                        try ResourceStoreValidation.requireActive(witness, in: db, scope: scope)
                    }
                }
            })
        }
    }
    func publication(_ record: ResourceOutputJournalRecord) throws -> CommitOutcome<ResourceSnapshot>? {
        try queue.read { db in try validate(db); return try record.publication(in: db, scope: scope) }
    }
    func captureSnapshot(_ record: ResourceOutputJournalRecord) throws -> CapturedImportSnapshot {
        try queue.read { db in try validate(db); return try record.captureSnapshot(in: db, scope: scope) }
    }
    func imageSnapshot(_ record: ResourceOutputJournalRecord) throws -> ImageEditSnapshot {
        try queue.read { db in try validate(db); return try record.imageSnapshot(in: db, scope: scope) }
    }
    private func permitsOutput(_ input: ResourceOutputPreparationInput, in db: Database) throws -> Bool {
        guard try FileImportReservations.allowsOutput(input, in: db, scope: scope) else { return false }
        if case .fileImport = input { return true }
        return try LocalRequestLedger.kind(input.reference, in: db) == nil
    }
    private func outputIsFree(_ output: ContentVersionRef, in db: Database) throws -> Bool {
        guard try !LocalRequestLedger.clipboardRecordReserves(output.object, in: db) else { return false }
        let args: StatementArguments = [scope.library.rawValue.uuidString, output.object.object.rawValue.uuidString, output.contentRevision.rawValue.uuidString]
        return try !LocalRequestLedger.clipboardRecordReserves(output.object, in: db) &&
            Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND object=? AND version=?", arguments: args) == nil &&
            Row.fetchOne(db, sql: "SELECT 1 FROM resource_versions WHERE library=? AND object=? AND revision=?", arguments: args) == nil
    }
    private func qualify(_ reference: CommitRequestRef) throws {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
    }
    private func validate(_ db: Database) throws {
        try WriteAuditStamp.validateNamespace(db); try TaskStoreSchema.validateExisting(db, scope: scope)
    }
}
enum OutputPreparation {
    case prepared(ResourceOutputJournalRecord)
    case indeterminate(CommitRequestRef)
    case rejected(CommitRejection)
}

extension ResourceOutputJournalStore {
    func prepareCapture(_ input: CapturedImportInput, source: any ResourceByteSource) throws -> CapturedImportPreparation {
        switch try prepare(.capture(input), source: source) {
        case .prepared(let record): return try .prepared(captureSnapshot(record))
        case .indeterminate(let ref): return .indeterminate(ref)
        case .rejected(let reason): return .rejected(reason)
        }
    }
    func prepareImage(_ input: ImageEditPreparationInput, source: any ResourceByteSource) throws -> ImageEditPreparation {
        switch try prepare(.imageEdit(input), source: source) {
        case .prepared(let record): return try .prepared(imageSnapshot(record))
        case .indeterminate(let ref): return .indeterminate(ref)
        case .rejected(let reason): return .rejected(reason)
        }
    }
    func readCapture(_ ref: CommitRequestRef) throws -> CapturedImportSnapshot? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db)
            guard let record = try ResourceOutputJournalRecord.read(ref, in: db, scope: scope), record.input.purpose == "capture" else { return nil }
            return try record.captureSnapshot(in: db, scope: scope)
        }
    }
    func readImage(_ ref: CommitRequestRef) throws -> ImageEditSnapshot? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db)
            guard let record = try ResourceOutputJournalRecord.read(ref, in: db, scope: scope), record.input.purpose == "imageEdit" else { return nil }
            return try record.imageSnapshot(in: db, scope: scope)
        }
    }
    func readImage(output: ContentVersionRef) throws -> ImageEditSnapshot? {
        guard output.object.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db)
            guard let record = try ResourceOutputJournalRecord.read(output: output, in: db, scope: scope),
                  record.input.purpose == "imageEdit" else { return nil }
            return try record.imageSnapshot(in: db, scope: scope)
        }
    }
    func capturePage(limit: Int, after: CommitRequestRef?) throws -> CapturedImportPage {
        try pageBounds(limit, after: after)
        return try queue.read { db in
            try validate(db)
            let records = try rows(purpose: "capture", limit: limit, after: after, in: db)
            let items = try records.prefix(limit).map { try $0.captureSnapshot(in: db, scope: scope) }
            return .init(items: items, next: records.count > limit ? items.last?.reference : nil)
        }
    }
    func imagePage(limit: Int, after: CommitRequestRef?) throws -> ImageEditPage {
        try pageBounds(limit, after: after)
        return try queue.read { db in
            try validate(db)
            let records = try rows(purpose: "imageEdit", limit: limit, after: after, in: db)
            let items = try records.prefix(limit).map { try $0.imageSnapshot(in: db, scope: scope) }
            return .init(items: items, next: records.count > limit ? items.last?.reference : nil)
        }
    }
    func resolve(_ ref: CommitRequestRef, purpose: String) throws -> CommitOutcome<ResourceSnapshot>? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db)
            if let record = try ResourceOutputJournalRecord.read(ref, in: db, scope: scope) {
                guard record.input.purpose == purpose else { return .rejected(.requestIdentityMismatch) }
                return try record.publication(in: db, scope: scope)
            }
            if try LocalRequestLedger.kind(ref, in: db) != nil { return .rejected(.requestIdentityMismatch) }
            return nil
        }
    }
    private func pageBounds(_ limit: Int, after: CommitRequestRef?) throws {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after { try qualify(after) }
    }
    private func rows(purpose: String, limit: Int, after: CommitRequestRef?, in db: Database) throws -> [ResourceOutputJournalRecord] {
        try Row.fetchAll(db, sql: """
            SELECT * FROM resource_outputs WHERE library=? AND purpose=? AND (invocation>? OR (invocation=? AND request>?))
            ORDER BY invocation,request LIMIT ?
            """, arguments: [scope.library.rawValue.uuidString, purpose, after?.invocation.rawValue.uuidString ?? "",
                after?.invocation.rawValue.uuidString ?? "", after?.request.rawValue.uuidString ?? "", limit + 1])
            .map { try ResourceOutputJournalRecord(row: $0, scope: scope) }
    }
}

private enum AuditedJournalWrite<Value> {
    case committed(Value)
    case indeterminate
}

extension ResourceOutputJournalStore {
    func saveDraft(_ snapshot: ImageEditDraftSnapshot, expected: ImageEditDraftRevision?) throws -> ImageEditDraftWriteOutcome {
        guard snapshot.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        do {
            switch try auditedWrite({ try ImageEditDraftRecord.save(snapshot, expected: expected, in: $0, scope: scope) }) {
            case .committed(let result): return result
            case .indeterminate: return .indeterminate(snapshot.stamp)
            }
        } catch { throw TemporaryTaskStore.mapped(error) }
    }
    func readDraft(_ reference: ImageEditDraftRef) throws -> ImageEditDraftSnapshot? {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in try validate(db); return try ImageEditDraftRecord.read(reference, in: db, scope: scope)?.snapshot }
    }
    func draftPage(limit: Int, after: ImageEditDraftID?) throws -> ImageEditDraftPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM image_drafts WHERE library=? AND deleted=0 AND draft>? ORDER BY draft LIMIT ?",
                arguments: [scope.library.rawValue.uuidString, after?.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { row -> ImageEditDraftSnapshot in
                guard let snapshot = try ImageEditDraftRecord(row: row, scope: scope).snapshot else { throw TaskPersistenceError.corruptRecord }
                return snapshot
            }
            return .init(items: items, next: rows.count > limit ? items.last?.reference.draft : nil)
        }
    }
    func removeDraft(_ request: ImageEditDraftRemoval) throws -> ImageEditDraftRemovalOutcome {
        guard request.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        do {
            switch try auditedWrite({ try ImageEditDraftRecord.remove(request, in: $0, scope: scope) }) {
            case .committed(let result): return result
            case .indeterminate: return .indeterminate(request.revision)
            }
        } catch { throw TemporaryTaskStore.mapped(error) }
    }
}

extension ResourceOutputJournalStore {
    func prepareRecord(_ input: ClipboardRecordInput) throws -> ClipboardRecordPreparation {
        guard input.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        let proposed = try ClipboardRecordJournal(input: input)
        do {
            let result = try auditedWrite { db in
                if let prior = try ClipboardRecordJournal.read(input.reference, in: db, scope: scope) {
                    guard try ClipboardRecordCoding.encode(prior.input) == ClipboardRecordCoding.encode(input) else { throw OutputJournalMismatch() }
                    return try prior.snapshot(in: db, scope: scope)
                }
                guard try LocalRequestLedger.kind(input.reference, in: db) == nil,
                      try LocalRequestLedger.clipboardRecordReserves(input.record.metadata.reference.object, in: db) == false,
                      try !FileImportBatchJournal.reserves(input.record.metadata.reference.object, in: db),
                      try Row.fetchOne(db, sql: """
                        SELECT 1 FROM objects WHERE library=? AND object=? UNION ALL SELECT 1 FROM clipboard_records WHERE library=? AND object=?
                        UNION ALL SELECT 1 FROM resource_outputs WHERE library=? AND object=?
                        """,
                        arguments: [scope.library.rawValue.uuidString, input.record.metadata.reference.object.object.rawValue.uuidString,
                            scope.library.rawValue.uuidString, input.record.metadata.reference.object.object.rawValue.uuidString,
                            scope.library.rawValue.uuidString, input.record.metadata.reference.object.object.rawValue.uuidString]) == nil else {
                    throw OutputJournalMismatch()
                }
                try proposed.insert(in: db)
                return try proposed.snapshot(in: db, scope: scope)
            }
            switch result {
            case .committed(let value): return .prepared(value)
            case .indeterminate: return .indeterminate(input.reference)
            }
        } catch is OutputJournalMismatch { return .rejected(.requestIdentityMismatch) }
    }
    func readRecordBinding(_ ref: CommitRequestRef) throws -> ClipboardRecordSnapshot? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db); return try ClipboardRecordJournal.read(ref, in: db, scope: scope)?.snapshot(in: db, scope: scope)
        }
    }
    func recordBindingPage(limit: Int, after: CommitRequestRef?) throws -> ClipboardRecordPage {
        try pageBounds(limit, after: after)
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM clipboard_records WHERE library=? AND (invocation>? OR (invocation=? AND request>?))
                ORDER BY invocation,request LIMIT ?
                """, arguments: [scope.library.rawValue.uuidString, after?.invocation.rawValue.uuidString ?? "",
                    after?.invocation.rawValue.uuidString ?? "", after?.request.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try ClipboardRecordJournal(row: $0, scope: scope).snapshot(in: db, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.input.reference : nil)
        }
    }
    func resolveRecordBinding(_ ref: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db)
            if let row = try ClipboardRecordJournal.read(ref, in: db, scope: scope) { return try row.snapshot(in: db, scope: scope).publication }
            if try LocalRequestLedger.kind(ref, in: db) != nil { return .rejected(.requestIdentityMismatch) }
            return nil
        }
    }

    func prepareClipboard(_ input: ClipboardRetentionInput, bytes: any ResourceByteSource) throws -> ClipboardRetentionPreparation {
        switch try prepare(.clipboard(input), source: bytes) {
        case .prepared(let record):
            return try .prepared(queue.read { db in try validate(db); return try record.clipboardSnapshot(in: db, scope: scope) })
        case .indeterminate(let ref): return .indeterminate(ref)
        case .rejected(let reason): return .rejected(reason)
        }
    }
    func readClipboard(_ ref: CommitRequestRef) throws -> ClipboardRetentionSnapshot? {
        guard ref.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db)
            guard let record = try ResourceOutputJournalRecord.read(ref, in: db, scope: scope),
                  record.input.purpose == "clipboard" else { return nil }
            return try record.clipboardSnapshot(in: db, scope: scope)
        }
    }
    func clipboardPage(observation: UUID?, limit: Int, after: CommitRequestRef?) throws -> ClipboardRetentionPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after, after.library != scope.library { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM resource_outputs WHERE library=? AND purpose='clipboard' AND (? IS NULL OR observation=?)
                AND (invocation>? OR (invocation=? AND request>?)) ORDER BY invocation,request LIMIT ?
                """, arguments: [scope.library.rawValue.uuidString, observation?.uuidString, observation?.uuidString,
                    after?.invocation.rawValue.uuidString ?? "", after?.invocation.rawValue.uuidString ?? "",
                    after?.request.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try ResourceOutputJournalRecord(row: $0, scope: scope).clipboardSnapshot(in: db, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.input.reference : nil)
        }
    }
}

extension ResourceOutputJournalStore {
    func prepareRich(_ proposal: ClipboardRichProposal) throws -> ClipboardRichPreparation {
        guard proposal.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        do {
            switch try auditedWrite({ try ClipboardRichJournal.prepare(proposal, in: $0, scope: scope) }) {
            case .committed(let row): return .prepared(row)
            case .indeterminate: return .indeterminate(proposal.reference)
            }
        } catch is OutputJournalMismatch { return .rejected(.requestIdentityMismatch) }
    }
    func acceptRich(_ value: ClipboardRichAcceptance) throws -> ClipboardRichPreparation {
        guard value.proposal.reference.library == scope.library else { return .rejected(.scopeMismatch) }
        do {
            switch try auditedWrite({ try ClipboardRichJournal.accept(value, in: $0, scope: scope) }) {
            case .committed(let row): return .prepared(row)
            case .indeterminate: return .indeterminate(value.proposal.reference)
            }
        } catch is OutputJournalMismatch { return .rejected(.requestIdentityMismatch) }
    }
    func readRich(_ ref: CommitRequestRef) throws -> ClipboardRichSnapshot? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db); return try ClipboardRichJournal.read(ref, in: db, scope: scope)?.snapshot(in: db, scope: scope)
        }
    }
    func richPage(_ limit: Int, after: CommitRequestRef?) throws -> ClipboardRichPage {
        try pageBounds(limit, after: after)
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM clipboard_conversions WHERE library=? AND (invocation>? OR (invocation=? AND request>?))
                ORDER BY invocation,request LIMIT ?
                """, arguments: [scope.library.rawValue.uuidString, after?.invocation.rawValue.uuidString ?? "",
                    after?.invocation.rawValue.uuidString ?? "", after?.request.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try ClipboardRichJournal(row: $0, scope: scope).snapshot(in: db, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.proposal.reference : nil)
        }
    }
    func resolveRich(_ ref: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        try qualify(ref)
        return try queue.read { db in
            try validate(db)
            if let row = try ClipboardRichJournal.read(ref, in: db, scope: scope) { return try row.snapshot(in: db, scope: scope).publication }
            if try LocalRequestLedger.kind(ref, in: db) != nil { return .rejected(.requestIdentityMismatch) }
            return nil
        }
    }
}

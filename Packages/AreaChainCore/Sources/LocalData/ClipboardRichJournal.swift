import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct ClipboardRichJournal {
    let proposal: ClipboardRichProposal
    let accepted: Set<String>?
    init(_ proposal: ClipboardRichProposal, accepted: Set<String>? = nil) {
        self.proposal = proposal; self.accepted = accepted
    }
    init(row: Row, scope: LibraryScope) throws {
        do {
            proposal = try ClipboardRichCoding.proposal(from: row["input"])
            accepted = try (row["accepted"] as Data?).map { try ClipboardRichCoding.losses(from: $0) }
            if let accepted { _ = try ClipboardRichAcceptance(proposal: proposal, lossIDs: accepted) }
            let ref = proposal.reference, source = proposal.source.reference, object = proposal.record.metadata.reference.object
            guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
                  row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
                  row["observation"] as String == proposal.observation.id.uuidString, row["object"] as String == object.object.rawValue.uuidString,
                  row["source_object"] as String == source.object.object.rawValue.uuidString,
                  row["source_version"] as String == source.contentRevision.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        try Row.fetchOne(db, sql: "SELECT * FROM clipboard_conversions WHERE library=? AND invocation=? AND request=?",
            arguments: [scope.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
            .map { try .init(row: $0, scope: scope) }
    }
    static func prepare(_ proposal: ClipboardRichProposal, in db: Database, scope: LibraryScope) throws -> ClipboardRichSnapshot {
        if let old = try read(proposal.reference, in: db, scope: scope) {
            guard try ClipboardRichCoding.encode(old.proposal) == ClipboardRichCoding.encode(proposal) else { throw OutputJournalMismatch() }
            return try old.snapshot(in: db, scope: scope)
        }
        let object = proposal.record.metadata.reference.object.object.rawValue.uuidString, library = scope.library.rawValue.uuidString
        guard try LocalRequestLedger.kind(proposal.reference, in: db) == nil,
              try !FileImportBatchJournal.reserves(proposal.record.metadata.reference.object, in: db),
              try Row.fetchOne(db, sql: """
                SELECT 1 FROM objects WHERE library=? AND object=? UNION ALL SELECT 1 FROM clipboard_records WHERE library=? AND object=?
                UNION ALL SELECT 1 FROM clipboard_conversions WHERE library=? AND object=? UNION ALL
                SELECT 1 FROM resource_outputs WHERE library=? AND object=?
                """, arguments: [library, object, library, object, library, object, library, object]) == nil else { throw OutputJournalMismatch() }
        let row = Self(proposal); try row.validateSource(in: db, scope: scope)
        let ref = proposal.reference, source = proposal.source.reference
        try db.execute(sql: """
            INSERT INTO clipboard_conversions(library,invocation,request,observation,object,source_object,source_version,input,accepted)
            VALUES (?,?,?,?,?,?,?,?,NULL)
            """, arguments: [library, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString, proposal.observation.id.uuidString,
                object, source.object.object.rawValue.uuidString, source.contentRevision.rawValue.uuidString, try ClipboardRichCoding.encode(proposal)])
        return try row.snapshot(in: db, scope: scope)
    }
    static func accept(_ value: ClipboardRichAcceptance, in db: Database, scope: LibraryScope) throws -> ClipboardRichSnapshot {
        guard let old = try read(value.proposal.reference, in: db, scope: scope),
              try ClipboardRichCoding.encode(old.proposal) == ClipboardRichCoding.encode(value.proposal),
              old.accepted == nil || old.accepted == value.lossIDs else { throw OutputJournalMismatch() }
        let ref = value.proposal.reference
        if old.accepted == nil {
            try db.execute(sql: "UPDATE clipboard_conversions SET accepted=? WHERE library=? AND invocation=? AND request=? AND accepted IS NULL",
                arguments: [try ClipboardRichCoding.losses(value.lossIDs), scope.library.rawValue.uuidString,
                    ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
        }
        return try Self(value.proposal, accepted: value.lossIDs).snapshot(in: db, scope: scope)
    }
    func snapshot(in db: Database, scope: LibraryScope) throws -> ClipboardRichSnapshot {
        let ref = proposal.reference
        let publication: CommitOutcome<RecordAggregateSnapshot>?
        if let kind = try LocalRequestLedger.recordedKind(ref, in: db) {
            guard accepted != nil, kind == .record, let saved = try RecordRequestRecord.read(ref, in: db, scope: scope),
                  try RecordSnapshotCoding.encode(saved.request) == RecordSnapshotCoding.encode(proposal.request), saved.commitID != nil,
                  saved.baseline == nil, saved.output == proposal.record else { throw TaskPersistenceError.corruptRecord }
            publication = saved.outcome
        } else {
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM objects WHERE library=? AND object=?",
                arguments: [scope.library.rawValue.uuidString, proposal.record.metadata.reference.object.object.rawValue.uuidString]) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            publication = nil
        }
        return try .init(proposal: proposal, acceptedLossIDs: accepted, publication: publication)
    }
    private func validateSource(in db: Database, scope: LibraryScope) throws {
        let source = proposal.source.reference
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
            arguments: [scope.library.rawValue.uuidString, source.object.object.rawValue.uuidString, source.contentRevision.rawValue.uuidString]),
              try ResourceStoreValidation.version(row, scope: scope) == proposal.source,
              let producer = try ResourceOutputJournalRecord.read(output: source, in: db, scope: scope),
              case .clipboard(let archived) = producer.input, archived.observation == proposal.observation else { throw TaskPersistenceError.corruptRecord }
    }
    static func validateAll(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM clipboard_conversions")
        while let raw = try cursor.next() {
            try cancellation?.check(); let row = try Self(row: raw, scope: scope)
            try row.validateSource(in: db, scope: scope)
            for table in ["resource_outputs", "clipboard_records"] {
                guard try Row.fetchOne(db, sql: "SELECT 1 FROM \(table) WHERE library=? AND invocation=? AND request=?",
                    arguments: [scope.library.rawValue.uuidString, row.proposal.reference.invocation.rawValue.uuidString,
                        row.proposal.reference.request.rawValue.uuidString]) == nil else { throw TaskPersistenceError.corruptRecord }
            }
            _ = try row.snapshot(in: db, scope: scope)
        }
    }
}

extension TemporaryTaskStore: ClipboardRichConversionPort {
    public func prepareClipboardRich(_ proposal: ClipboardRichProposal) throws -> ClipboardRichPreparation { try imageEditStore.prepareRich(proposal) }
    public func acceptClipboardRich(_ value: ClipboardRichAcceptance) throws -> ClipboardRichPreparation { try imageEditStore.acceptRich(value) }
    public func readClipboardRich(_ ref: CommitRequestRef) throws -> ClipboardRichSnapshot? { try imageEditStore.readRich(ref) }
    public func listClipboardRich(limit: Int, after: CommitRequestRef? = nil) throws -> ClipboardRichPage { try imageEditStore.richPage(limit, after: after) }
    public func publishClipboardRich(_ ref: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot> {
        guard let row = try readClipboardRich(ref) else { return try resolveClipboardRich(ref) ?? .rejected(.unavailable) }
        if let publication = row.publication { return publication }
        guard row.acceptedLossIDs != nil else { return .rejected(.invalidInput) }
        return try commitRecord(row.proposal.request)
    }
    public func resolveClipboardRich(_ ref: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? { try imageEditStore.resolveRich(ref) }
}

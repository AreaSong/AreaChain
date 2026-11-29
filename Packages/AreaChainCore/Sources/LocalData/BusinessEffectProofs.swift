import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

struct BusinessEffectProofs {
    private struct Source {
        let kind: BusinessEffectKind
        let commit: CommitID
        var requestOrdinal: Int64?
        var version: ContentVersionRef?
    }

    private var entries: [CommitRequestRef: Source] = [:]
    var isEmpty: Bool { entries.isEmpty }

    static func read(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws -> Self {
        var result = Self()
        let rows = try Row.fetchCursor(db, sql: "SELECT rowid AS sequence, * FROM requests WHERE commit_id IS NOT NULL ORDER BY rowid")
        while let row = try rows.next() {
            try cancellation?.check()
            let request = try reference(row, scope: scope)
            let kind = row["kind"] as String
            let category: BusinessEffectKind
            if kind == "ocr" {
                guard try BusinessEffectLedger.isUserRevision(OCRSnapshotCoding.request(from: row["input"]).mutation) else { continue }
                category = .ocrRevision
            } else {
                guard let known = BusinessEffectKind(rawValue: kind) else { throw TaskPersistenceError.corruptRecord }
                category = known
            }
            if category == .resource, try BookmarkOfflineRows.assetReserved(request, in: db) { continue }
            result.entries[request] = try .init(kind: category, commit: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["commit_id"])),
                requestOrdinal: row["sequence"])
        }
        let archived = try Row.fetchCursor(db, sql: "SELECT * FROM bookmark_offline_jobs WHERE commit_id IS NOT NULL")
        while let row = try archived.next() {
            try cancellation?.check()
            let job = try BookmarkOfflineRows(row, scope: scope)
            guard result.entries[job.intent.request] == nil, let commit = job.commit else { throw TaskPersistenceError.corruptRecord }
            result.entries[job.intent.request] = .init(kind: .bookmarkOffline, commit: commit, version: job.intent.version)
        }
        return result
    }

    mutating func consume(_ fact: BusinessEffectRecord, after lastRequest: inout Int64, in db: Database, scope: LibraryScope) throws -> CollectionRequestRecord? {
        guard let request = fact.request else {
            try validatePrimitive(fact, in: db)
            return nil
        }
        guard let source = entries.removeValue(forKey: request), fact.commit == source.commit else { throw TaskPersistenceError.corruptRecord }
        if let ordinal = source.requestOrdinal {
            guard ordinal > lastRequest else { throw TaskPersistenceError.corruptRecord }
            lastRequest = ordinal
        }
        if source.kind == .collection {
            let kinds: [BusinessEffectKind] = [.collection, .collectionRename, .undo, .redo]
            guard kinds.contains(fact.kind), let row = try CollectionRequestRecord.read(request, in: db, scope: scope),
                  row.commit == fact.commit else { throw TaskPersistenceError.corruptRecord }
            if fact.command == nil, fact.object != nil || fact.revision != nil { throw TaskPersistenceError.corruptRecord }
            return row
        }
        guard fact.kind == source.kind, fact.command == nil, fact.object == source.version?.object,
              fact.revision == source.version?.contentRevision.rawValue else { throw TaskPersistenceError.corruptRecord }
        return nil
    }

    private func validatePrimitive(_ fact: BusinessEffectRecord, in db: Database) throws {
        let supported: [BusinessEffectKind] = [.primitiveTask, .primitiveDefinition, .primitiveOccurrence, .primitiveDocumentCreate, .primitiveDocumentEdit]
        guard supported.contains(fact.kind), let object = fact.object, let revision = fact.revision,
              fact.commit == nil, fact.command == nil else { throw TaskPersistenceError.corruptRecord }
        try CollectionStoreValidation.validateHistoryRoot(object, kind: "task", in: db)
        if fact.kind == .primitiveOccurrence {
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM occurrence_revisions WHERE library=? AND task=? AND revision=?",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, revision.uuidString]) != nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    private static func reference(_ row: Row, scope: LibraryScope) throws -> CommitRequestRef {
        guard row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        return try .init(library: scope.library, invocation: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["invocation"])),
            request: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["request"])))
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct ImageEditDraftRecord {
    let reference: ImageEditDraftRef
    let revision: ImageEditDraftRevision
    let snapshot: ImageEditDraftSnapshot?
    init(row: Row, scope: LibraryScope) throws {
        do {
            guard row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            reference = try .init(library: scope.library, draft: .init(validating: row["draft"]))
            revision = try .init(validating: row["revision"])
            let deleted: Int = row["deleted"]
            if deleted == 1 {
                guard row["payload"] as Data? == nil, row["source_object"] as String? == nil,
                      row["source_version"] as String? == nil else { throw TaskPersistenceError.corruptRecord }
                snapshot = nil
            } else {
                guard deleted == 0, let data = row["payload"] as Data? else { throw TaskPersistenceError.corruptRecord }
                let value = try ImageEditDraftCoding.snapshot(from: data)
                guard value.reference == reference, value.revision == revision,
                      row["source_object"] as String == value.body.definition.source.object.object.rawValue.uuidString,
                      row["source_version"] as String == value.body.definition.source.contentRevision.rawValue.uuidString else {
                    throw TaskPersistenceError.corruptRecord
                }
                snapshot = value
            }
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    static func read(_ reference: ImageEditDraftRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM image_drafts WHERE library=? AND draft=?",
            arguments: [scope.library.rawValue.uuidString, reference.draft.rawValue.uuidString]) else { return nil }
        return try .init(row: row, scope: scope)
    }
    static func save(_ snapshot: ImageEditDraftSnapshot, expected: ImageEditDraftRevision?, in db: Database,
                     scope: LibraryScope) throws -> ImageEditDraftWriteOutcome {
        let current = try read(snapshot.reference, in: db, scope: scope)
        if let current {
            if current.revision == snapshot.revision {
                guard let prior = current.snapshot, try ImageEditDraftCoding.encode(prior) == ImageEditDraftCoding.encode(snapshot) else {
                    return .rejected(.requestIdentityMismatch)
                }
                return .saved(prior)
            }
            guard expected == current.revision, let prior = current.snapshot else { return .conflict(current.snapshot) }
            if prior.body == snapshot.body { return .unchanged(prior) }
        } else if expected != nil { return .conflict(nil) }
        try validateSource(snapshot, in: db, scope: scope)
        let reference = snapshot.reference, source = snapshot.body.definition.source
        if let expected {
            try db.execute(sql: """
                UPDATE image_drafts SET revision=?,source_object=?,source_version=?,payload=?
                WHERE library=? AND draft=? AND revision=? AND deleted=0
                """, arguments: [snapshot.revision.rawValue.uuidString, source.object.object.rawValue.uuidString,
                    source.contentRevision.rawValue.uuidString, try ImageEditDraftCoding.encode(snapshot),
                    scope.library.rawValue.uuidString, reference.draft.rawValue.uuidString, expected.rawValue.uuidString])
        } else {
            try db.execute(sql: """
                INSERT INTO image_drafts(library,draft,revision,deleted,source_object,source_version,payload) VALUES (?,?,?,0,?,?,?)
                """, arguments: [scope.library.rawValue.uuidString, reference.draft.rawValue.uuidString, snapshot.revision.rawValue.uuidString,
                    source.object.object.rawValue.uuidString, source.contentRevision.rawValue.uuidString, try ImageEditDraftCoding.encode(snapshot)])
        }
        guard db.changesCount == 1, let saved = try read(reference, in: db, scope: scope)?.snapshot,
              try ImageEditDraftCoding.encode(saved) == ImageEditDraftCoding.encode(snapshot) else { throw TaskPersistenceError.corruptRecord }
        return .saved(saved)
    }
    static func remove(_ request: ImageEditDraftRemoval, in db: Database, scope: LibraryScope) throws -> ImageEditDraftRemovalOutcome {
        guard let current = try read(request.reference, in: db, scope: scope) else { return .conflict(nil) }
        if current.snapshot == nil, current.revision == request.revision { return .removed(request.revision) }
        guard current.revision == request.expectedRevision, current.snapshot != nil else { return .conflict(current.snapshot) }
        try db.execute(sql: """
            UPDATE image_drafts SET revision=?,deleted=1,source_object=NULL,source_version=NULL,payload=NULL
            WHERE library=? AND draft=? AND revision=? AND deleted=0
            """, arguments: [request.revision.rawValue.uuidString, scope.library.rawValue.uuidString, request.reference.draft.rawValue.uuidString,
                request.expectedRevision.rawValue.uuidString])
        guard db.changesCount == 1, let saved = try read(request.reference, in: db, scope: scope), saved.snapshot == nil,
              saved.revision == request.revision else { throw TaskPersistenceError.corruptRecord }
        return .removed(request.revision)
    }
    static func validateAll(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM image_drafts")
        while let row = try cursor.next() {
            try cancellation?.check()
            if let snapshot = try Self(row: row, scope: scope).snapshot { try validateSource(snapshot, in: db, scope: scope) }
        }
    }
    private static func validateSource(_ snapshot: ImageEditDraftSnapshot, in db: Database, scope: LibraryScope) throws {
        let required = [snapshot.body.definition.source, snapshot.body.baseline.content.reference]
        for source in required {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
                arguments: [scope.library.rawValue.uuidString, source.object.object.rawValue.uuidString, source.contentRevision.rawValue.uuidString]) else {
                throw ResourceValidation.versionUnavailable
            }
            let content = try ResourceStoreValidation.version(row, scope: scope)
            if source == snapshot.body.baseline.content.reference, content != snapshot.body.baseline.content { throw ResourceValidation.invalidVersion }
        }
    }
}

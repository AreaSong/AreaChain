import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 只限制批次尚未发布的目标与固定child请求；发布后的资源版本编辑保持原语义。
enum FileImportReservations {
    static func allowsOutput(_ input: ResourceOutputPreparationInput, in db: Database, scope: LibraryScope) throws -> Bool {
        guard try permitsResourceKind(input.version.object, in: db) else { return false }
        if case .fileImport(let member) = input {
            guard let parent = try FileImportBatchJournal.containing(member.request.reference, in: db, scope: scope),
                  parent.input.members.contains(member), try parent.permits(member, in: db, scope: scope) else { return false }
            return true
        }
        guard try FileImportBatchJournal.member(input.reference, in: db, scope: scope) == nil else { return false }
        return try !unpublishedObject(input.version.object, in: db)
    }
    static func allowsResource(_ request: LocalResourceRequest, in db: Database, scope: LibraryScope) throws -> Bool {
        guard try permitsResourceKind(request.mutation.target, in: db) else { return false }
        if let member = try FileImportBatchJournal.member(request.reference, in: db, scope: scope) {
            guard try ResourceSnapshotCoding.encode(member.request) == ResourceSnapshotCoding.encode(request),
                  let parent = try FileImportBatchJournal.containing(request.reference, in: db, scope: scope),
                  try parent.permits(member, in: db, scope: scope),
                  try ResourceOutputJournalRecord.read(request.reference, in: db, scope: scope)?.input == .fileImport(member) else { return false }
            return true
        }
        if case .create = request.mutation { return try !FileImportBatchJournal.reserves(request.mutation.target, in: db) }
        return try !unpublishedObject(request.mutation.target, in: db)
    }
    static func allowsStage(_ ref: CommitRequestRef, version: ContentVersionRef, in db: Database, scope: LibraryScope) throws -> Bool {
        guard try permitsResourceKind(version.object, in: db) else { return false }
        if let member = try FileImportBatchJournal.member(ref, in: db, scope: scope) {
            guard version == member.resource.content.reference,
                  let parent = try FileImportBatchJournal.containing(ref, in: db, scope: scope) else { return false }
            return try parent.permits(member, in: db, scope: scope)
        }
        return try !unpublishedObject(version.object, in: db)
    }
    private static func unpublishedObject(_ object: ObjectRef, in db: Database) throws -> Bool {
        try FileImportBatchJournal.reserves(object, in: db) && Row.fetchOne(db,
            sql: "SELECT 1 FROM resources WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) == nil
    }
    private static func permitsResourceKind(_ object: ObjectRef, in db: Database) throws -> Bool {
        let kind = try String.fetchOne(db, sql: "SELECT kind FROM objects WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
        return kind == nil || kind == "resource"
    }
}

import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

enum ResourceStoreValidation {
    static func validateHistory(_ request: ResourceRequestRecord, in db: Database, scope: LibraryScope) throws {
        for snapshot in [request.output] + (request.baseline.map { [$0] } ?? []) {
            try ContentRevisionHistory.require(.resource, object: snapshot.metadata.reference.object,
                revision: snapshot.metadata.reference.revision.rawValue.uuidString, in: db)
        }
        let required = [request.output.content] + (request.baseline.map { [$0.content] } ?? [])
        for content in required {
            let reference = content.reference
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
                arguments: [reference.object.library.rawValue.uuidString, reference.object.object.rawValue.uuidString,
                    reference.contentRevision.rawValue.uuidString]), try version(row, scope: scope) == content else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
    static func metadata(_ row: Row, scope: LibraryScope) throws -> ResourceMetadata {
        let value = try ResourceSnapshotCoding.metadata(from: row["payload"])
        guard value.reference.object.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
              row["object"] as String == value.reference.object.object.rawValue.uuidString,
              row["revision"] as String == value.reference.revision.rawValue.uuidString,
              row["recycled"] as Bool == value.isRecycled, row["kind"] as String == "resource",
              row["created_at"] as Double == value.createdAt.value.timeIntervalSinceReferenceDate else {
            throw TaskPersistenceError.corruptRecord
        }
        guard value.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }; return value
    }
    static func currentMetadata(_ reference: ObjectRef, in db: Database, scope: LibraryScope) throws -> ResourceMetadata? {
        try scope.validate(reference)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resources WHERE library=? AND object=?",
            arguments: [scope.library.rawValue.uuidString, reference.object.rawValue.uuidString]) else { return nil }
        let current = try metadata(row, scope: scope)
        guard try LifecycleEffect.lastRevision(of: reference, in: db) == current.lifecycleRevision?.rawValue.uuidString else {
            throw TaskPersistenceError.corruptRecord
        }
        return current
    }

    static func requireActive(_ witness: ResourceLifecycleWitness, in db: Database, scope: LibraryScope) throws {
        guard let metadata = try currentMetadata(witness.object, in: db, scope: scope), !metadata.isRecycled,
              witness == .init(metadata) else { throw ResourceValidation.unavailableLifecycle }
    }

    static func version(_ row: Row, scope: LibraryScope) throws -> ResourceContentVersion {
        let value = try ResourceSnapshotCoding.version(from: row["payload"])
        guard value.reference.object.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
              row["object"] as String == value.reference.object.object.rawValue.uuidString,
              row["revision"] as String == value.reference.contentRevision.rawValue.uuidString,
              row["digest"] as String == value.digest, row["byte_count"] as Int == value.byteCount else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let versions = try Row.fetchCursor(db, sql: "SELECT * FROM resource_versions")
        while let row = try versions.next() { try cancellation?.check(); _ = try version(row, scope: scope) }
        let resources = try Row.fetchCursor(db, sql: "SELECT * FROM resources")
        while let row = try resources.next() {
            try cancellation?.check()
            let value = try metadata(row, scope: scope)
            guard let current = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
                arguments: [row["library"] as String, row["object"] as String, row["current_revision"] as String]) else {
                throw TaskPersistenceError.corruptRecord
            }
            _ = try ResourceSnapshot(metadata: value, content: version(current, scope: scope))
        }
        // 全库准入只核业务元数据；某个外部字节丢失不阻断无关事项/记录，实际打开逐资源校验。
    }
}

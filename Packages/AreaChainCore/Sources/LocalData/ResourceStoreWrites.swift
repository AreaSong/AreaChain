import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func writeResource(_ value: ResourceSnapshot, old: ResourceSnapshot?, in db: Database) throws {
        let reference = value.metadata.reference.object, metadata = value.metadata
        if let old {
            try db.execute(sql: "UPDATE resources SET revision=?,current_revision=?,payload=?,recycled=? WHERE library=? AND object=? AND revision=?",
                arguments: [metadata.reference.revision.rawValue.uuidString, value.content.reference.contentRevision.rawValue.uuidString,
                    ResourceSnapshotCoding.encode(metadata), metadata.isRecycled, reference.library.rawValue.uuidString, reference.object.rawValue.uuidString,
                    old.metadata.reference.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
        } else {
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'resource')",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString])
            try db.execute(sql: """
                INSERT INTO resources(library,object,revision,current_revision,created_at,payload,recycled) VALUES (?,?,?,?,?,?,?)
                """, arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString,
                    metadata.reference.revision.rawValue.uuidString, value.content.reference.contentRevision.rawValue.uuidString,
                    metadata.createdAt.value.timeIntervalSinceReferenceDate, try ResourceSnapshotCoding.encode(metadata), metadata.isRecycled])
        }
        try ContentRevisionHistory.reserve(.resource, object: reference, revision: metadata.reference.revision.rawValue.uuidString, in: db)
        if let existing = try resourceVersion(value.content.reference, in: db) {
            guard existing == value.content else { throw ResourceValidation.invalidVersion }
        } else {
            let content = value.content
            try db.execute(sql: "INSERT INTO resource_versions(library,object,revision,digest,byte_count,payload) VALUES (?,?,?,?,?,?)",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString,
                    content.reference.contentRevision.rawValue.uuidString, content.digest, content.byteCount,
                    try ResourceSnapshotCoding.encode(content)])
        }
    }

    func commitNewResource(_ request: LocalResourceRequest, bytes: ResourceByteStore,
                           in db: Database) throws -> CommitOutcome<ResourceSnapshot> {
        _ = try LifecycleEffect.resource(request.mutation)
        if let output = try ResourceOutputJournalRecord.read(request.reference, in: db, scope: scope) {
            try output.requireActiveSource(in: db, scope: scope)
        }
        let baseline: ResourceSnapshot?
        if case .create = request.mutation {
            guard try !LocalRequestLedger.clipboardRecordReserves(request.mutation.target, in: db) else {
                throw TaskPersistenceError.duplicateIdentity
            }
            guard try objectKind(request.mutation.target, in: db) == nil else { throw TaskPersistenceError.duplicateIdentity }
            baseline = nil
        } else { baseline = try resource(request.mutation.target, in: db) }
        let change = try ResourcePreparation.apply(request.mutation, current: baseline)
        if baseline?.content != change.snapshot.content {
            if let oldVersion = try resourceVersion(change.snapshot.content.reference, in: db) {
                guard oldVersion == change.snapshot.content else { throw ResourceValidation.invalidVersion }
                _ = try bytes.read(oldVersion)
            } else { try bytes.validateStage(change.snapshot.content, request: request.reference) }
        }
        if change.changed { try writeResource(change.snapshot, old: baseline, in: db) }
        let record = ResourceRequestRecord(request: request, baseline: baseline, change: change)
        try record.insert(in: db)
        guard let savedRequest = try ResourceRequestRecord.read(request.reference, in: db, scope: scope), try record.matches(savedRequest),
              let saved = try resource(request.mutation.target, in: db),
              try ResourceSnapshotCoding.encode(saved) == ResourceSnapshotCoding.encode(change.snapshot) else { throw TaskPersistenceError.corruptRecord }
        if let commit = record.commitID { return .committed(.init(request: request.reference, commit: commit, output: record.output)) }
        return record.outcome
    }
}

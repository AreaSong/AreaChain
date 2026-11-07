import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    public func createDocument(_ document: ContentDocument) throws {
        try validate(document.owner.object)
        do {
            try queue.write { db in
                try TaskStoreSchema.validateRelations(db, scope: scope)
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
                try TaskStoreSchema.validateRelations(db, scope: scope)
            }
        } catch { throw documentError(error) }
    }

    public func applyDocument(_ edits: [DocumentEdit], context: DocumentEditContext) throws -> DocumentMutation {
        try validate(context.owner.object)
        do {
            return try queue.write { db in
                try TaskStoreSchema.validateRelations(db, scope: scope)
                guard let current = try document(context.owner, in: db) else { throw TaskPersistenceError.missingObject }
                guard current.revision == context.expectedRevision else { throw TaskPersistenceError.staleRevision }
                let mutation = try current.applying(edits, context: context)
                guard case .changed(let changed) = mutation else { return mutation }
                try db.execute(sql: "UPDATE documents SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                    arguments: [changed.document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(changed.document),
                        scope.library.rawValue.uuidString, context.owner.object.object.rawValue.uuidString, context.expectedRevision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
                try TaskStoreSchema.validateRelations(db, scope: scope)
                return mutation
            }
        } catch { throw documentError(error) }
    }

    private func documentError(_ error: Error) -> Error {
        if Self.mapped(error) as? TaskPersistenceError == .invalidOccurrence { return DocumentPersistenceError.invalidDocument }
        return Self.mapped(error)
    }
}

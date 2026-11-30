import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum HistoryReferenceFailure: Error { case unavailable }
enum FixedDocumentReferenceFailure: Error { case unavailable }

extension TemporaryTaskStore {
    func taskIsRecycled(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT recycled FROM tasks WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) == true
    }

    func recordIsRecycled(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT recycled FROM records WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) == true
    }

    func validateNewDocumentReferences(from old: ContentDocument?, to updated: ContentDocument, in db: Database) throws {
        let prior = Set(old?.relations ?? [])
        for relation in updated.relations where !prior.contains(relation) {
            let target = relation.target.object
            if try objectKind(target, in: db) == "resource" {
                guard try activeResource(target, in: db) != nil else { throw FixedDocumentReferenceFailure.unavailable }
                continue
            }
            let kind = try documentTargetKind(target, after: updated, in: db)
            guard let kind else { continue }
            if kind == .record, try recordIsRecycled(target, in: db) { throw FixedDocumentReferenceFailure.unavailable }
            if kind == .taskDescription, try taskIsRecycled(target, in: db) { throw FixedDocumentReferenceFailure.unavailable }
            if case .fixed(let version) = relation.target,
               try !hasDocumentVersion(version, kind: kind, after: updated, in: db) {
                throw FixedDocumentReferenceFailure.unavailable
            }
        }
    }

    /// 已有的原关系保持可见。只在事务内校验本次补回或改向的关系，资源字节继续由打开入口读取。
    func validateRestoredReferences(from old: ContentDocument, to restored: ContentDocument, in db: Database) throws {
        let prior = Dictionary(uniqueKeysWithValues: old.blocks.map { ($0.id, $0) })
        for block in restored.blocks where prior[block.id] != block {
            guard case .reference(let type, let relation) = block.content else { continue }
            try validate(relation.target.object)
            guard try canRestoreReference(relation.target, type: type, after: restored, in: db) else {
                throw HistoryReferenceFailure.unavailable
            }
        }
    }

    private func canRestoreReference(_ target: ContentReference, type: DocumentReferenceKind, after: ContentDocument,
                                     in db: Database) throws -> Bool {
        let object = target.object
        let kind = try objectKind(object, in: db)
        if type == .resource {
            guard kind == "resource", let value = try activeResource(object, in: db), value.metadata.protection == .ordinary else { return false }
            if case .fixed(let version) = target { return try resourceVersion(version, in: db) != nil }
            return true
        }
        if kind == "bookmark" {
            guard let value = try BookmarkStoreRows.read(object, in: db, scope: scope), !value.isRecycled else { return false }
            if case .fixed(let version) = target { return try BookmarkOfflineRows.version(version, in: db) != nil }
            return true
        }
        guard kind == "record" || kind == "task" else { return false }
        if kind == "record" {
            guard try activeRecordAggregate(object, in: db)?.metadata.protection == .ordinary else { return false }
        } else if try definition(object, in: db)?.isRecycled != false { return false }
        let documentKind: DocumentOwner.Kind = kind == "task" ? .taskDescription : .record
        if case .fixed(let version) = target { return try hasDocumentVersion(version, kind: documentKind, after: after, in: db) }
        if object == after.owner.object { return true }
        return try document(.init(object: object, kind: documentKind), in: db) != nil
    }

    private func documentTargetKind(_ object: ObjectRef, after: ContentDocument, in db: Database) throws -> DocumentOwner.Kind? {
        if object == after.owner.object { return after.owner.kind }
        switch try objectKind(object, in: db) {
        case "record": return .record
        case "task": return .taskDescription
        default: return nil
        }
    }

    private func hasDocumentVersion(_ version: ContentVersionRef, kind: DocumentOwner.Kind, after: ContentDocument,
                                    in db: Database) throws -> Bool {
        let owner = DocumentOwner(object: version.object, kind: kind)
        if owner == after.owner, version == after.version { return true }
        return try ContentRevisionHistory.document(version, owner: owner, in: db) != nil
    }
}

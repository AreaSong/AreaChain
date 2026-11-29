import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum HistoryReferenceFailure: Error { case unavailable }

extension TemporaryTaskStore {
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
            guard kind == "resource", let value = try resource(object, in: db), value.metadata.protection == .ordinary else { return false }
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
            guard try recordAggregate(object, in: db)?.metadata.protection == .ordinary else { return false }
        } else if try definition(object, in: db) == nil { return false }
        let current = object == after.owner.object ? after : try document(.init(object: object, kind: kind == "task" ? .taskDescription : .record), in: db)
        guard let current else { return false }
        if case .fixed(let version) = target { return current.version == version }
        return true
    }
}

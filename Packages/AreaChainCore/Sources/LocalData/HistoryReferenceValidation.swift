import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum HistoryReferenceFailure: Error { case unavailable }
enum RecordReferenceFailure: Error { case unavailable }

extension TemporaryTaskStore {
    func recordIsRecycled(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT recycled FROM records WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) == true
    }

    func validateNewRecordReferences(from old: ContentDocument?, to updated: ContentDocument, in db: Database) throws {
        let prior = Set(old?.relations ?? [])
        for relation in updated.relations where !prior.contains(relation) {
            let target = relation.target.object
            let isSelf = target == updated.owner.object && updated.owner.kind == .record
            guard try isSelf || objectKind(target, in: db) == "record" else { continue }
            guard try !recordIsRecycled(target, in: db) else { throw RecordReferenceFailure.unavailable }
            if case .fixed(let version) = relation.target {
                let actual = try isSelf ? updated.version : document(.init(object: target, kind: .record), in: db)?.version
                guard actual == version else { throw RecordReferenceFailure.unavailable }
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
            guard try activeRecordAggregate(object, in: db)?.metadata.protection == .ordinary else { return false }
        } else if try definition(object, in: db) == nil { return false }
        let current = object == after.owner.object ? after : try document(.init(object: object, kind: kind == "task" ? .taskDescription : .record), in: db)
        guard let current else { return false }
        if case .fixed(let version) = target { return current.version == version }
        return true
    }
}

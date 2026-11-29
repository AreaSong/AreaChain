import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

struct BusinessEffectRecord {
    let id: Int64
    let kind: BusinessEffectKind
    let request: CommitRequestRef?
    let commit: CommitID?
    let object: ObjectRef?
    let revision: UUID?
    let command: BusinessHistoryCommand?

    init(_ row: Row, scope: LibraryScope) throws {
        let library = scope.library
        guard row["library"] as String == library.rawValue.uuidString,
              let kind = BusinessEffectKind(rawValue: row["kind"]) else { throw TaskPersistenceError.corruptRecord }
        self.kind = kind; id = row["ordinal"]
        let invocation = try (row["invocation"] as String?).map { try InvocationID(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        let identity = try (row["request"] as String?).map { try CommitRequestID(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        guard (invocation == nil) == (identity == nil) else { throw TaskPersistenceError.corruptRecord }
        if let invocation, let identity { request = .init(library: library, invocation: invocation, request: identity) }
        else { request = nil }
        commit = try (row["commit_id"] as String?).map { try .init(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        object = try (row["object"] as String?).map { try .init(library: library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID($0))) }
        revision = try (row["revision"] as String?).map(ParentTopologyHistory.canonicalUUID)
        if kind == .undo || kind == .redo {
            guard let request, let object, let revision, let head = row["expected_head"] as Int64?,
                  let source = row["source"] as Int64?, let expected = row["expected_revision"] as String?,
                  let date = row["occurred"] as Double? else { throw TaskPersistenceError.corruptRecord }
            command = try .init(reference: request, direction: kind == .undo ? .undo : .redo,
                candidate: .init(head: head, source: source,
                    current: .init(object: object, revision: .init(rawValue: ParentTopologyHistory.canonicalUUID(expected)))),
                newRevision: .init(rawValue: revision), time: Instant(Date(timeIntervalSinceReferenceDate: date)))
        } else {
            guard (row["expected_head"] as Int64?) == nil, (row["source"] as Int64?) == nil,
                  (row["expected_revision"] as String?) == nil, (row["occurred"] as Double?) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            command = nil
        }
    }

    func event(collection: CollectionRequestRecord? = nil) -> BusinessHistoryEvent {
        let showTitles = kind == .collectionRename || command != nil
        return .init(id: id, kind: kind, request: request, commit: commit, object: collection?.output.reference.object ?? object,
            source: command?.candidate.source, previousTitle: showTitles ? collection?.baseline?.title : nil,
            title: showTitles ? collection?.output.title : nil)
    }
}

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
    let occurrence: OccurrenceRef?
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
        if let value = row["occurrence"] as String? {
            guard let object else { throw TaskPersistenceError.corruptRecord }
            occurrence = try .init(task: object, occurrence: .init(rawValue: ParentTopologyHistory.canonicalUUID(value)))
        } else { occurrence = nil }
        revision = try (row["revision"] as String?).map(ParentTopologyHistory.canonicalUUID)
        if kind == .undo || kind == .redo {
            guard let request, let object, let revision, let head = row["expected_head"] as Int64?,
                  let source = row["source"] as Int64?, let expected = row["expected_revision"] as String?,
                  let date = row["occurred"] as Double? else { throw TaskPersistenceError.corruptRecord }
            let prior = try ObjectRevision(rawValue: ParentTopologyHistory.canonicalUUID(expected))
            let target: BusinessHistoryTarget = occurrence.map { .occurrence(.init(occurrence: $0, revision: prior)) }
                ?? .collection(.init(object: object, revision: prior))
            command = try .init(reference: request, direction: kind == .undo ? .undo : .redo,
                candidate: .init(head: head, source: source, current: target),
                newRevision: .init(rawValue: revision), time: Instant(Date(timeIntervalSinceReferenceDate: date)))
        } else {
            guard (row["expected_head"] as Int64?) == nil, (row["source"] as Int64?) == nil,
                  (row["expected_revision"] as String?) == nil, (row["occurred"] as Double?) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            command = nil
        }
    }

    func event(_ evidence: BusinessEffectEvidence? = nil) -> BusinessHistoryEvent {
        if case .task(let record)? = evidence {
            let output = record.output, showState = kind == .taskState || command != nil
            return .init(id: id, kind: kind, request: request, commit: commit, object: output.definition.reference.object,
                occurrence: output.occurrence.reference, source: command?.candidate.source, title: showState ? output.definition.title : nil,
                previousState: showState ? record.baseline?.occurrence.state : nil, state: showState ? output.occurrence.state : nil)
        }
        let collection: CollectionRequestRecord?
        if case .collection(let record)? = evidence { collection = record } else { collection = nil }
        let showTitles = kind == .collectionRename || command != nil
        return .init(id: id, kind: kind, request: request, commit: commit, object: collection?.output.reference.object ?? object,
            occurrence: occurrence, source: command?.candidate.source, previousTitle: showTitles ? collection?.baseline?.title : nil,
            title: showTitles ? collection?.output.title : nil)
    }
}

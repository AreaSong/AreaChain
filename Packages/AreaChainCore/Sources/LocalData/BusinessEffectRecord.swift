import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct BusinessEffectRecord {
    let id: Int64
    let kind: BusinessEffectKind
    let request: CommitRequestRef?
    let commit: CommitID?
    let object: ObjectRef?
    let occurrence: OccurrenceRef?
    let revision: UUID?
    let command: BusinessHistoryCommand?
    let groupControl: GroupControl?
    let parentControl: ParentControl?
    let requestCutoff: Int64?
    let primitiveOccurrence: TaskOccurrence?
    let primitiveDefinition: TaskDefinition?
    let lifecycleTime: Instant?

    struct GroupControl {
        let head: Int64
        let source: Int64
        let time: Instant
    }

    struct ParentControl {
        let anchor: GroupControl
        let graph: ObjectRevision
    }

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
        requestCutoff = row["request_cutoff"]
        primitiveOccurrence = try (row["primitive_occurrence"] as Data?).map(TaskGroupCoding.primitive(from:))
        primitiveDefinition = try (row["primitive_definition"] as Data?).map(TaskGroupCoding.primitiveDefinition(from:))
        let priorOccurrence = try (row["expected_occurrence_revision"] as String?).map(ParentTopologyHistory.canonicalUUID)
        let priorContent = try (row["expected_content"] as String?).map(ParentTopologyHistory.canonicalUUID)
        let proposedContent = try (row["content_revision"] as String?).map(ParentTopologyHistory.canonicalUUID)
        let targetKind: String? = row["target_kind"]
        if LifecycleEffect.kinds.contains(kind) {
            guard let value: Double = row["occurred"] else { throw TaskPersistenceError.corruptRecord }
            lifecycleTime = try Instant(Date(timeIntervalSinceReferenceDate: value))
        } else { lifecycleTime = nil }
        if targetKind == "taskParent" {
            guard kind == .undo || kind == .redo, request != nil, commit != nil, object != nil, occurrence == nil, revision != nil,
                  priorOccurrence == nil, priorContent == nil, proposedContent == nil else { throw TaskPersistenceError.corruptRecord }
            guard let graph = row["expected_revision"] as String? else { throw TaskPersistenceError.corruptRecord }
            parentControl = try .init(anchor: Self.historyAnchor(row, ordinal: id),
                                      graph: .init(rawValue: ParentTopologyHistory.canonicalUUID(graph)))
            command = nil; groupControl = nil
        } else if targetKind == "taskGroup" {
            parentControl = nil
            guard kind == .undo || kind == .redo, request != nil, commit != nil, object != nil, occurrence == nil, revision == nil,
                  priorOccurrence == nil, priorContent == nil, proposedContent == nil, (row["expected_revision"] as String?) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            groupControl = try Self.historyAnchor(row, ordinal: id)
            command = nil
        } else if kind == .undo || kind == .redo {
            parentControl = nil
            groupControl = nil
            guard let request, let object, let revision, let head = row["expected_head"] as Int64?,
                  let source = row["source"] as Int64?, let expected = row["expected_revision"] as String?,
                  let date = row["occurred"] as Double? else { throw TaskPersistenceError.corruptRecord }
            let prior = try ObjectRevision(rawValue: ParentTopologyHistory.canonicalUUID(expected))
            let target = try Self.target(object: object, occurrence: occurrence, metadata: prior,
                occurrenceRevision: priorOccurrence, content: priorContent, kind: targetKind)
            guard (target.document != nil) == (proposedContent != nil) else { throw TaskPersistenceError.corruptRecord }
            command = try .init(reference: request, direction: kind == .undo ? .undo : .redo,
                candidate: .init(head: head, source: source, current: target),
                newRevision: .init(rawValue: revision), newContentRevision: proposedContent.map(ContentRevision.init(rawValue:)),
                time: Instant(Date(timeIntervalSinceReferenceDate: date)))
        } else {
            parentControl = nil
            groupControl = nil
            guard (row["expected_head"] as Int64?) == nil, (row["source"] as Int64?) == nil,
                  (row["expected_revision"] as String?) == nil, lifecycleTime != nil || (row["occurred"] as Double?) == nil,
                  priorOccurrence == nil, priorContent == nil, proposedContent == nil, targetKind == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            command = nil
        }
        try validatePrimitiveEvidence()
    }

    private func validatePrimitiveEvidence() throws {
        guard (request == nil || kind == .bookmarkOffline) == (requestCutoff != nil),
              requestCutoff.map({ $0 >= 0 }) ?? true,
              (primitiveOccurrence != nil) == (kind == .primitiveTask || kind == .primitiveOccurrence),
              (primitiveDefinition != nil) == (kind == .primitiveTask || kind == .primitiveDefinition) else {
            throw TaskPersistenceError.corruptRecord
        }
        if let primitiveDefinition {
            guard primitiveDefinition.reference.object == object, primitiveDefinition.reference.revision.rawValue == revision else {
                throw TaskPersistenceError.corruptRecord
            }
            if let primitiveOccurrence { try TemporaryTaskStore.requirePrimitiveStart(primitiveDefinition, occurrence: primitiveOccurrence) }
        }
        if let primitiveOccurrence {
            guard primitiveOccurrence.reference.task == object,
                  kind == .primitiveTask || (primitiveOccurrence.reference == occurrence && primitiveOccurrence.revision.rawValue == revision),
                  kind != .primitiveTask || !primitiveOccurrence.facts.contains(where: { $0.restoration != nil }) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    private static func historyAnchor(_ row: Row, ordinal: Int64) throws -> GroupControl {
        guard let head = row["expected_head"] as Int64?, let source = row["source"] as Int64?,
              source > 0, source <= head, head < ordinal, let date = row["occurred"] as Double? else {
            throw TaskPersistenceError.corruptRecord
        }
        return try .init(head: head, source: source, time: Instant(Date(timeIntervalSinceReferenceDate: date)))
    }

    private static func target(object: ObjectRef, occurrence: OccurrenceRef?, metadata: ObjectRevision,
                               occurrenceRevision: UUID?, content: UUID?, kind: String?) throws -> BusinessHistoryTarget {
        let ref = ObjectRevisionRef(object: object, revision: metadata)
        if let kind {
            if kind == "taskDefinition", occurrence == nil, occurrenceRevision == nil, let content {
                return .taskDefinition(.init(metadata: ref, content: .init(object: object, contentRevision: .init(rawValue: content))))
            }
            guard occurrenceRevision == nil, content == nil else { throw TaskPersistenceError.corruptRecord }
            if kind == "taskPriority", occurrence == nil { return .taskPriority(ref) }
            if kind == "taskReminders", let occurrence { return .taskReminders(.init(occurrence: occurrence, revision: metadata)) }
            if kind == "taskSchedule", let occurrence { return .taskSchedule(.init(occurrence: occurrence, revision: metadata)) }
            throw TaskPersistenceError.corruptRecord
        }
        if let content {
            let document = EditedDocumentRevisionRef(metadata: ref, content: .init(object: object, contentRevision: .init(rawValue: content)))
            if let occurrence, let occurrenceRevision {
                return .taskDescription(.init(occurrence: occurrence, revision: .init(rawValue: occurrenceRevision)), document)
            }
            guard occurrence == nil, occurrenceRevision == nil else { throw TaskPersistenceError.corruptRecord }
            return .recordContent(document)
        }
        guard occurrenceRevision == nil else { throw TaskPersistenceError.corruptRecord }
        return occurrence.map { .occurrence(.init(occurrence: $0, revision: metadata)) } ?? .collection(ref)
    }

    func event(_ evidence: BusinessEffectEvidence? = nil) -> BusinessHistoryEvent {
        if case .taskParent(let record)? = evidence {
            return .init(id: id, kind: kind, request: request, commit: commit, object: record.output.child)
        }
        if case .taskParentHistory(let record)? = evidence {
            return .init(id: id, kind: kind, request: request, commit: commit, object: record.output.child,
                         source: record.command.candidate.source)
        }
        if case .taskGroup(let record)? = evidence {
            return .init(id: id, kind: kind, request: request, commit: commit, object: record.output.root.task)
        }
        if case .taskGroupHistory(let record)? = evidence {
            return .init(id: id, kind: kind, request: request, commit: commit, object: record.command.candidate.root,
                         source: record.command.candidate.source)
        }
        if case .taskLifecycle(let record)? = evidence {
            return .init(id: id, kind: kind, request: request, commit: commit, object: object, title: record.output.definition.title)
        }
        if case .taskDefinition(let record)? = evidence {
            let before = record.baseline.definition, after = record.output.definition
            let changesPriority = before.priority != after.priority
            return .init(id: id, kind: kind, request: request, commit: commit, object: after.reference.object,
                source: command?.candidate.source, previousTitle: before.title.utf8.elementsEqual(after.title.utf8) ? nil : before.title,
                title: after.title, previousPriority: changesPriority ? before.priority : nil, priority: changesPriority ? after.priority : nil)
        }
        if case .tag(let record)? = evidence {
            let value = record.output
            let before: String?
            if case .rename = record.request.mutation { before = record.baseline?.tag.name } else { before = nil }
            return .init(id: id, kind: kind, request: request, commit: commit,
                object: value.membership?.member.object ?? value.tag.reference.object, previousTitle: before, title: value.tag.name)
        }
        if case .task(let record)? = evidence {
            let output = record.output
            let showState: Bool
            if case .occurrence? = command?.candidate.current { showState = true } else { showState = kind == .taskState }
            let showEdit = kind == .taskEdit || command?.candidate.current.document != nil
            let showPriority: Bool
            if case .taskPriority? = command?.candidate.current { showPriority = true } else { showPriority = kind == .taskPriority }
            let showReminders: Bool
            if case .taskReminders? = command?.candidate.current { showReminders = true }
            else { showReminders = kind == .taskReminders || kind == .taskDerivedReminders }
            let showSchedule: Bool
            if case .taskSchedule? = command?.candidate.current { showSchedule = true } else { showSchedule = kind == .taskSchedule }
            let previous = record.baseline?.definition.title
            return .init(id: id, kind: kind, request: request, commit: commit, object: output.definition.reference.object,
                occurrence: output.occurrence.reference, source: command?.candidate.source,
                previousTitle: showEdit && previous.map({ !$0.utf8.elementsEqual(output.definition.title.utf8) }) == true ? previous : nil,
                title: showState || showEdit || showPriority || showReminders || showSchedule ? output.definition.title : nil,
                previousState: showState ? record.baseline?.occurrence.state : nil, state: showState ? output.occurrence.state : nil,
                previousPriority: showPriority ? record.baseline?.definition.priority : nil,
                priority: showPriority ? output.definition.priority : nil,
                previousReminders: showReminders ? record.baseline?.occurrence.timing.reminders : nil,
                reminders: showReminders ? output.occurrence.timing.reminders : nil,
                previousSchedule: showSchedule ? record.baseline?.occurrence.timing.schedule : nil,
                schedule: showSchedule ? output.occurrence.timing.schedule : nil)
        }
        if case .record(let record)? = evidence {
            let title = record.output.metadata.title, previous = record.baseline?.metadata.title
            let show = kind == .recordEdit || kind == .recordRecycle || kind == .recordRestore || command != nil
            return .init(id: id, kind: kind, request: request, commit: commit, object: record.output.metadata.reference.object,
                source: command?.candidate.source,
                previousTitle: show && !RecordMetadata.literalTitleEqual(previous, title) ? previous : nil, title: show ? title : nil)
        }
        let collection: CollectionRequestRecord?
        if case .collection(let record)? = evidence { collection = record } else { collection = nil }
        let showTitles = kind == .collectionRename || kind == .collectionQueryEdit || command != nil
        return .init(id: id, kind: kind, request: request, commit: commit, object: collection?.output.reference.object ?? object,
            occurrence: occurrence, source: command?.candidate.source, previousTitle: showTitles ? collection?.baseline?.title : nil,
            title: showTitles ? collection?.output.title : nil)
    }

    func requireTaskGroupControl(_ record: TaskGroupHistoryRequestRecord) throws {
        let value = record.command, target = value.candidate
        guard let groupControl, request == value.reference, commit == record.commit, object == target.root,
              kind.rawValue == value.direction.rawValue, groupControl.source == target.source,
              groupControl.head == target.head, groupControl.time == value.time else { throw TaskPersistenceError.corruptRecord }
    }

    func requireTaskParentControl(_ record: TaskParentHistoryRequestRecord) throws {
        let value = record.command, target = value.candidate
        guard let parentControl, request == value.reference, commit == record.commit, object == target.assignment.child,
              kind.rawValue == value.direction.rawValue, parentControl.anchor.source == target.source,
              parentControl.anchor.head == target.head, parentControl.anchor.time == value.time,
              parentControl.graph == target.assignment.revision, revision == value.newGraphRevision.rawValue else {
            throw TaskPersistenceError.corruptRecord
        }
    }
}

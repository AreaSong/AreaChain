import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

/// 只有已核实的补偿才建立逻辑等价。普通写入颁发的新修订始终是新的逻辑节点。
struct DocumentRevisionLineage {
    private var metadataAliases: [ObjectRevisionRef: ObjectRevisionRef] = [:]
    private var contentAliases: [ContentVersionRef: ContentVersionRef] = [:]

    func matches(_ physical: EditedDocumentRevisionRef, _ expected: EditedDocumentRevisionRef) -> Bool {
        matchesMetadata(physical.metadata, expected.metadata) &&
            (contentAliases[physical.content] ?? physical.content) == (contentAliases[expected.content] ?? expected.content)
    }

    func matchesMetadata(_ physical: ObjectRevisionRef, _ expected: ObjectRevisionRef) -> Bool {
        (metadataAliases[physical] ?? physical) == (metadataAliases[expected] ?? expected)
    }

    mutating func linkMetadata(_ physical: ObjectRevisionRef, to source: ObjectRevisionRef) {
        metadataAliases[physical] = metadataAliases[source] ?? source
    }

    mutating func link(_ physical: EditedDocumentRevisionRef, to source: EditedDocumentRevisionRef, prior: EditedDocumentRevisionRef) throws {
        let meta = metadataAliases[source.metadata] ?? source.metadata
        let content = contentAliases[source.content] ?? source.content
        if physical.metadata == prior.metadata {
            guard (metadataAliases[physical.metadata] ?? physical.metadata) == meta else { throw TaskPersistenceError.corruptRecord }
        } else { metadataAliases[physical.metadata] = meta }
        if physical.content == prior.content {
            guard (contentAliases[physical.content] ?? physical.content) == content else { throw TaskPersistenceError.corruptRecord }
        } else { contentAliases[physical.content] = content }
    }
}

struct DocumentBusinessHistory {
    private(set) var lineage = DocumentRevisionLineage()
    private var taskEdits: [Int64: TaskRequestRecord] = [:]
    private var priorities: [Int64: TaskRequestRecord] = [:]
    private var recordEdits: [Int64: RecordRequestRecord] = [:]
    private var records: [ObjectRef: RecordAggregateSnapshot] = [:]

    func record(_ object: ObjectRef) -> EditedDocumentRevisionRef? { records[object].map { Self.reference($0) } }

    mutating func observe(_ fact: BusinessEffectRecord, task: TaskRequestRecord) throws {
        if fact.kind == .taskEdit {
            guard task.baseline != nil else { throw TaskPersistenceError.corruptRecord }
            taskEdits[fact.id] = task
        }
        if case .descriptionHistory = task.request.mutation {
            guard let command = fact.command, let original = taskEdits[command.candidate.source],
                  let before = original.baseline, let prior = task.baseline else { throw TaskPersistenceError.corruptRecord }
            let source = command.direction == .undo ? before : original.output
            try lineage.link(Self.reference(task.output), to: Self.reference(source), prior: Self.reference(prior))
        }
        if fact.kind == .taskPriority {
            guard task.baseline != nil else { throw TaskPersistenceError.corruptRecord }
            priorities[fact.id] = task
        }
        if case .priorityHistory = task.request.mutation {
            guard let command = fact.command, let original = priorities[command.candidate.source],
                  let before = original.baseline else { throw TaskPersistenceError.corruptRecord }
            let source = command.direction == .undo ? before : original.output
            lineage.linkMetadata(task.output.definition.reference, to: source.definition.reference)
        }
    }

    func priorityOccurrence(_ source: Int64) -> OccurrenceRef? { priorities[source]?.output.occurrence.reference }

    func preparePriority(_ command: BusinessHistoryCommand, target: ObjectRevisionRef, actual: TaskAggregateSnapshot) throws -> BusinessHistoryWrite {
        guard let original = priorities[command.candidate.source], let before = original.baseline,
              actual.definition.reference == target, actual.occurrence.reference == original.output.occurrence.reference,
              command.newContentRevision == nil, command.newRevision != target.revision else { throw TaskPersistenceError.staleRevision }
        let expected = command.direction == .undo ? original.output.definition : before.definition
        let source = command.direction == .undo ? before.definition : original.output.definition
        guard lineage.matchesMetadata(target, expected.reference), Self.sameDefinition(actual.definition, expected) else {
            throw TaskPersistenceError.staleRevision
        }
        let edit = TaskPriorityEdit(reference: actual.occurrence.reference, expectedDefinition: target.revision,
            newDefinition: command.newRevision, priority: source.priority)
        return .taskPriority(actual, .init(reference: command.reference, mutation: .priorityHistory(edit)))
    }

    mutating func observe(_ fact: BusinessEffectRecord, record: RecordRequestRecord) throws {
        let object = record.output.metadata.reference.object
        guard record.baseline == records[object] else { throw TaskPersistenceError.corruptRecord }
        if fact.kind == .recordEdit {
            guard record.baseline != nil else { throw TaskPersistenceError.corruptRecord }
            recordEdits[fact.id] = record
        }
        if let command = fact.command {
            guard let original = recordEdits[command.candidate.source], let before = original.baseline,
                  let prior = record.baseline else { throw TaskPersistenceError.corruptRecord }
            let source = command.direction == .undo ? before : original.output
            try lineage.link(Self.reference(record.output), to: Self.reference(source), prior: Self.reference(prior))
        }
        records[object] = record.output
    }

    func prepareTask(_ command: BusinessHistoryCommand, occurrence: OccurrenceRevisionRef,
                     target: EditedDocumentRevisionRef, actual: TaskAggregateSnapshot) throws -> BusinessHistoryWrite {
        guard let original = taskEdits[command.candidate.source], let before = original.baseline,
              let version = command.newContentRevision, Self.reference(actual) == target,
              actual.occurrence.reference == occurrence.occurrence, actual.occurrence.revision == occurrence.revision,
              original.output.occurrence.reference == occurrence.occurrence else { throw TaskPersistenceError.staleRevision }
        let expected = command.direction == .undo ? original.output : before
        let source = command.direction == .undo ? before : original.output
        guard lineage.matches(target, Self.reference(expected)), Self.sameDefinition(actual.definition, expected.definition),
              actual.document.blocks == expected.document.blocks else { throw TaskPersistenceError.staleRevision }
        let document = makeDocument(original: original.request.reference, source: source.document, current: actual.document, revision: version)
        let edit = TaskDescriptionHistoryEdit(reference: occurrence.occurrence, expectedDefinition: target.metadata.revision,
            newDefinition: command.newRevision, title: source.definition.title, document: document)
        return .taskDescription(actual, .init(reference: command.reference, mutation: .descriptionHistory(edit)))
    }

    func prepareRecord(_ command: BusinessHistoryCommand, target: EditedDocumentRevisionRef) throws -> BusinessHistoryWrite {
        guard let original = recordEdits[command.candidate.source], let before = original.baseline,
              let actual = records[target.metadata.object], let version = command.newContentRevision,
              Self.reference(actual) == target, original.output.metadata.reference.object == target.metadata.object else {
            throw TaskPersistenceError.staleRevision
        }
        let expected = command.direction == .undo ? original.output : before
        let source = command.direction == .undo ? before : original.output
        let old = actual.metadata
        guard lineage.matches(target, Self.reference(expected)), old.day == expected.metadata.day,
              RecordMetadata.literalTitleEqual(old.title, expected.metadata.title), old.createdAt == expected.metadata.createdAt,
              old.protection == .ordinary, source.metadata.protection == .ordinary,
              actual.document.blocks == expected.document.blocks else { throw TaskPersistenceError.staleRevision }
        let metadata = RecordMetadata(reference: .init(object: target.metadata.object, revision: command.newRevision), title: source.metadata.title,
            day: source.metadata.day, createdAt: old.createdAt, modifiedAt: max(old.modifiedAt, command.time), protection: old.protection)
        let document = makeDocument(original: original.request.reference, source: source.document, current: actual.document, revision: version)
        let edit = RecordContentHistoryEdit(metadata: metadata, expectedRevision: old.reference.revision, document: document)
        return .recordContent(actual, .init(reference: command.reference, mutation: .contentHistory(edit)))
    }

    private func makeDocument(original: CommitRequestRef, source: ContentDocument, current: ContentDocument,
                              revision: ContentRevision) -> DocumentHistoryEdit {
        .init(original: original, source: source, context: .init(owner: current.owner, expectedRevision: current.revision, newRevision: revision))
    }

    func validateRecords(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT r.payload AS metadata, d.payload AS document FROM records r JOIN documents d ON d.library=r.library AND d.object=r.object
            WHERE r.library=?
            """, arguments: [scope.library.rawValue.uuidString])
        var remaining = records
        while let row = try rows.next() {
            try cancellation?.check()
            let value = try RecordAggregateSnapshot(metadata: RecordSnapshotCoding.metadata(from: row["metadata"]),
                document: TaskSnapshotCoding.document(from: row["document"]))
            guard remaining.removeValue(forKey: value.metadata.reference.object) == value else { throw TaskPersistenceError.corruptRecord }
        }
        guard remaining.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }

    static func reference(_ value: TaskAggregateSnapshot) -> EditedDocumentRevisionRef {
        .init(metadata: value.definition.reference, content: value.document.version)
    }

    static func reference(_ value: RecordAggregateSnapshot) -> EditedDocumentRevisionRef {
        .init(metadata: value.metadata.reference, content: value.document.version)
    }

    static func sameDefinition(_ left: TaskDefinition, _ right: TaskDefinition) -> Bool {
        left.reference.object == right.reference.object && left.title.utf8.elementsEqual(right.title.utf8) && left.kind == right.kind &&
            left.availability == right.availability && left.allowsSkipping == right.allowsSkipping && left.priority == right.priority
    }
}

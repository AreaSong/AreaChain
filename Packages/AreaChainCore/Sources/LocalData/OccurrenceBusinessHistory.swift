import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 只保存同一全库历史重放中的执行证据。撤销与重做的顺序仍由公共投影掌管。
struct OccurrenceBusinessHistory {
    private var heads: [OccurrenceRef: TaskAggregateSnapshot] = [:]
    private var originals: [Int64: TaskRequestRecord] = [:]
    private var groups: [Int64: TaskGroupRequestRecord] = [:]
    private var occurrenceHeads: [OccurrenceRef: TaskOccurrence] = [:]
    private var occurrenceRefs: [ObjectRef: Set<OccurrenceRef>] = [:]
    private var taskKinds: [ObjectRef: TaskDefinition.Kind] = [:]
    private var taskBodies: Set<ObjectRef> = []
    private var restored: [OccurrenceRef: [Int: OccurrenceFact]] = [:]

    func current(_ reference: OccurrenceRef) -> OccurrenceRevisionRef? {
        heads[reference].map { .init(occurrence: reference, revision: $0.occurrence.revision) }
    }

    func head(_ reference: OccurrenceRef) -> TaskAggregateSnapshot? { heads[reference] }

    func prepare(_ command: BusinessHistoryCommand, target: OccurrenceRevisionRef, lineage: DocumentRevisionLineage) throws -> BusinessHistoryWrite {
        guard let original = originals[command.candidate.source], let baseline = original.baseline,
              let actual = heads[target.occurrence], actual.occurrence.revision == target.revision,
              actual.occurrence.reference == original.output.occurrence.reference, command.newRevision != target.revision else {
            throw TaskPersistenceError.staleRevision
        }
        let expected = command.direction == .undo ? original.output : baseline
        let desired = command.direction == .undo ? baseline : original.output
        try Self.requireStateInputs(actual, expected: expected, lineage: lineage)
        let edit = TaskAggregateHistoryEdit(reference: target.occurrence,
            context: .init(expectedRevision: target.revision, newRevision: command.newRevision),
            restoration: .init(original: original.request.reference, expected: expected.occurrence.effectiveState,
                restored: desired.occurrence.effectiveState), time: command.time)
        return .occurrence(actual, .init(reference: command.reference, mutation: .stateHistory(edit)))
    }

    private static func requireStateInputs(_ actual: TaskAggregateSnapshot, expected: TaskAggregateSnapshot,
                                           lineage: DocumentRevisionLineage) throws {
        guard lineage.matches(DocumentBusinessHistory.reference(actual), DocumentBusinessHistory.reference(expected)),
              DocumentBusinessHistory.sameDefinition(actual.definition, expected.definition), actual.document.blocks == expected.document.blocks,
              actual.occurrence.definitionRevision == expected.occurrence.definitionRevision,
              actual.occurrence.timing == expected.occurrence.timing, actual.occurrence.allowsSkipping == expected.occurrence.allowsSkipping,
              actual.occurrence.effectiveState == expected.occurrence.effectiveState else { throw TaskPersistenceError.staleRevision }
    }

    func groupCandidate(head: Int64, source: Int64) -> TaskGroupHistoryCandidate? {
        guard let group = groups[source] else { return nil }
        var members: [TaskGroupHistoryMember] = []
        for changed in group.output.changed {
            let ref = changed.occurrence.reference
            guard let actual = heads[ref], !actual.definition.isRecycled else { return nil }
            members.append(.init(current: .init(occurrence: ref, revision: actual.occurrence.revision),
                                 lifecycle: actual.definition.lifecycle?.revision))
        }
        return .init(head: head, source: source, root: group.output.root.task, members: members)
    }

    func prepareGroup(_ command: TaskGroupHistoryCommand, lineage: DocumentRevisionLineage)
        throws -> (before: [TaskAggregateSnapshot], after: [TaskAggregateSnapshot]) {
        guard let original = groups[command.candidate.source], command.reference.library == original.output.root.task.library,
              command.edits.map(\.target) == original.output.changed.map(\.occurrence.reference) else {
            throw TaskPersistenceError.staleRevision
        }
        let undo = command.direction == .undo
        let sources = zip(original.baseline, original.output.changed)
        var before: [TaskAggregateSnapshot] = [], after: [TaskAggregateSnapshot] = []
        for ((initial, executed), edit) in zip(sources, command.edits) {
            try Task.checkCancellation()
            guard let actual = heads[edit.target] else { throw TaskPersistenceError.staleRevision }
            let expected = undo ? executed : initial, desired = undo ? initial : executed
            try Self.requireStateInputs(actual, expected: expected, lineage: lineage)
            let restoration = OccurrenceHistoryRestoration(original: original.request.reference,
                expected: expected.occurrence.effectiveState, restored: desired.occurrence.effectiveState)
            let value = try actual.occurrence.restoringHistory(restoration,
                context: .init(expectedRevision: actual.occurrence.revision, newRevision: edit.newRevision), at: command.time)
            before.append(actual)
            after.append(try .init(definition: actual.definition, occurrence: value.occurrence, document: actual.document))
        }
        return (before, after)
    }

    mutating func observeGroup(_ fact: BusinessEffectRecord, record: TaskGroupRequestRecord) throws {
        guard record.commit != nil, groups[fact.id] == nil else { throw TaskPersistenceError.corruptRecord }
        try requireGroupOccurrences(record)
        groups[fact.id] = record
        for (before, after) in zip(record.baseline, record.output.changed) {
            let ref = before.occurrence.reference
            if let known = heads[ref], known != before { throw TaskPersistenceError.corruptRecord }
            heads[ref] = after
            observeOccurrence(after.occurrence)
        }
    }

    func requireGroupOccurrences(_ record: TaskGroupRequestRecord) throws {
        for node in record.request.snapshot.nodes {
            try Task.checkCancellation()
            let ref = node.occurrence.reference
            guard isRelationshipEndpoint(ref.task), occurrenceRefs[ref.task] == [ref],
                  occurrenceHeads[ref] == node.occurrence else { throw TaskPersistenceError.corruptRecord }
        }
    }

    func isRelationshipEndpoint(_ object: ObjectRef) -> Bool {
        taskKinds[object] == .oneTime && taskBodies.contains(object) && occurrenceRefs[object]?.count == 1
    }

    mutating func observeGroupHistory(_ record: TaskGroupHistoryRequestRecord) throws {
        for member in record.output {
            let occurrence = member.occurrence, index = occurrence.facts.count - 1
            guard let last = occurrence.facts.last, last.restoration != nil,
                  restored[occurrence.reference, default: [:]].updateValue(last, forKey: index) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            heads[occurrence.reference] = member
            observeOccurrence(occurrence)
        }
    }

    func prepareReminders(_ command: BusinessHistoryCommand, target: OccurrenceRevisionRef) throws -> BusinessHistoryWrite {
        guard let original = originals[command.candidate.source], case .reminders = original.request.mutation,
              let baseline = original.baseline, let actual = heads[target.occurrence],
              actual.occurrence.revision == target.revision, command.newRevision != target.revision,
              original.output.occurrence.reference == target.occurrence else { throw TaskPersistenceError.staleRevision }
        let expected = command.direction == .undo ? original.output : baseline
        let desired = command.direction == .undo ? baseline : original.output
        guard actual.occurrence.timing.reminders == expected.occurrence.timing.reminders else { throw TaskPersistenceError.staleRevision }
        let edit = TaskRemindersEdit(reference: target.occurrence,
            context: .init(expectedRevision: target.revision, newRevision: command.newRevision), reminders: desired.occurrence.timing.reminders)
        return .taskReminders(actual, .init(reference: command.reference, mutation: .remindersHistory(edit)))
    }

    func prepareSchedule(_ command: BusinessHistoryCommand, target: OccurrenceRevisionRef) throws -> BusinessHistoryWrite {
        guard let original = originals[command.candidate.source], case .timing = original.request.mutation,
              let baseline = original.baseline, let actual = heads[target.occurrence],
              actual.occurrence.revision == target.revision, command.newRevision != target.revision,
              original.output.occurrence.reference == target.occurrence else { throw TaskPersistenceError.staleRevision }
        let expected = command.direction == .undo ? original.output : baseline
        let desired = command.direction == .undo ? baseline : original.output
        guard actual.occurrence.timing.schedule == expected.occurrence.timing.schedule else { throw TaskPersistenceError.staleRevision }
        let edit = TaskScheduleHistoryEdit(reference: target.occurrence,
            context: .init(expectedRevision: target.revision, newRevision: command.newRevision), schedule: desired.occurrence.timing.schedule)
        return .taskSchedule(actual, .init(reference: command.reference, mutation: .scheduleHistory(edit)))
    }

    mutating func observe(_ fact: BusinessEffectRecord, task: TaskRequestRecord) throws {
        let occurrence = task.output.occurrence, reference = occurrence.reference
        if let prior = heads[reference], prior != task.baseline { throw TaskPersistenceError.corruptRecord }
        if let known = occurrenceHeads[reference], known != task.baseline?.occurrence { throw TaskPersistenceError.corruptRecord }
        if fact.kind == .taskState || fact.kind == .taskReminders || fact.kind == .taskSchedule {
            guard task.baseline != nil else { throw TaskPersistenceError.corruptRecord }
            originals[fact.id] = task
        }
        if case .stateHistory = task.request.mutation {
            let index = occurrence.facts.count - 1
            guard let last = occurrence.facts.last, last.restoration != nil,
                  restored[reference, default: [:]].updateValue(last, forKey: index) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        switch task.request.mutation {
        case .edit, .descriptionHistory, .priority, .priorityHistory:
            guard let before = task.baseline else { throw TaskPersistenceError.corruptRecord }
            try updateSharedContent(from: .init(before), to: .init(task.output))
        default: break
        }
        heads[reference] = task.output
        observeOccurrence(occurrence)
        observeGroupEndpoint(.init(task.output))
    }

    mutating func updateSharedContent(from baseline: TaskDefinitionContent, to output: TaskDefinitionContent) throws {
        for (key, prior) in heads where key.task == output.definition.reference.object {
            guard TaskDefinitionContent(prior) == baseline else { throw TaskPersistenceError.corruptRecord }
            heads[key] = try TaskAggregateSnapshot(definition: output.definition, occurrence: prior.occurrence, document: output.document)
        }
        observeGroupEndpoint(output)
    }

    mutating func observeGroupEndpoint(_ content: TaskDefinitionContent) {
        let object = content.definition.reference.object
        taskKinds[object] = content.definition.kind
        taskBodies.insert(object)
    }

    private mutating func observeOccurrence(_ value: TaskOccurrence) {
        guard value.recurrence == nil else { return }
        occurrenceRefs[value.reference.task, default: []].insert(value.reference)
        occurrenceHeads[value.reference] = value
    }

    mutating func observePrimitive(_ fact: BusinessEffectRecord) throws {
        guard fact.request == nil, let object = fact.object else { return }
        if let metadata = fact.primitiveDefinition { taskKinds[object] = metadata.kind }
        if fact.kind == .primitiveDocumentCreate, taskKinds[object] != nil { taskBodies.insert(object) }
        if let value = fact.primitiveOccurrence {
            try OccurrenceRestorationProof.require(value, expected: restored[value.reference, default: [:]])
            if fact.kind == .primitiveOccurrence {
                guard let previous = occurrenceHeads[value.reference], let last = value.facts.last, last.restoration == nil,
                      try previous.applying(last.command, context: .init(expectedRevision: previous.revision, newRevision: value.revision),
                                            fact: last.time) == .changed(value) else { throw TaskPersistenceError.corruptRecord }
            } else if occurrenceHeads[value.reference] != nil { throw TaskPersistenceError.corruptRecord }
            observeOccurrence(value)
        }
        if let reference = fact.occurrence {
            heads.removeValue(forKey: reference)
        }
        else { invalidate(object) }
    }

    private mutating func invalidate(_ object: ObjectRef) {
        heads = heads.filter { $0.key.task != object }
    }

    func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        var remaining = Set(heads.keys).union(restored.keys).union(occurrenceHeads.keys)
        var verified = Set<ObjectRef>()
        let rows = try Row.fetchCursor(db, sql: """
            SELECT o.*, t.payload AS definition, d.payload AS description, r.task AS recurrence_owner FROM occurrences o
            LEFT JOIN tasks t ON t.library=o.library AND t.object=o.task
            LEFT JOIN documents d ON d.library=o.library AND d.object=o.task
            LEFT JOIN task_recurrence_rules r ON r.library=o.library AND r.task=o.task AND r.ordinal=0
            """)
        while let row = try rows.next() {
            try cancellation?.check()
            let reference = try OccurrenceRestorationProof.reference(row, scope: scope)
            let value = try TaskStoreRowValidation.occurrence(row, reference: reference)
            try TaskRecurrenceRows.validateOccurrence(value, configured: row["recurrence_owner"] as String? != nil, in: db)
            try OccurrenceRestorationProof.require(value, expected: restored[reference, default: [:]])
            if let known = occurrenceHeads[reference], known != value { throw TaskPersistenceError.corruptRecord }
            if let head = heads[reference] {
                guard head.occurrence == value else { throw TaskPersistenceError.corruptRecord }
                if verified.insert(reference.task).inserted { try validateContents(head, row: row) }
            }
            remaining.remove(reference)
        }
        guard remaining.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }

    private func validateContents(_ head: TaskAggregateSnapshot, row: Row) throws {
        guard let sourceDefinition = row["definition"] as Data?, let sourceDocument = row["description"] as Data? else {
            throw TaskPersistenceError.corruptRecord
        }
        let definition = try TaskSnapshotCoding.definition(from: sourceDefinition)
        guard definition.reference == head.definition.reference, DocumentBusinessHistory.sameDefinition(definition, head.definition),
              try TaskSnapshotCoding.document(from: sourceDocument) == head.document else { throw TaskPersistenceError.corruptRecord }
    }
}

enum OccurrenceRestorationProof {
    static func reference(_ row: Row, scope: LibraryScope) throws -> OccurrenceRef {
        guard row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        return try .init(task: .init(library: scope.library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["task"]))),
            occurrence: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["occurrence"])))
    }

    static func require(_ value: TaskOccurrence, expected: [Int: OccurrenceFact]) throws {
        var count = 0
        for (index, fact) in value.facts.enumerated() where fact.restoration != nil {
            guard expected[index] == fact else { throw TaskPersistenceError.corruptRecord }
            count += 1
        }
        guard count == expected.count else { throw TaskPersistenceError.corruptRecord }
    }

    static func require(_ value: TaskOccurrence, in db: Database, scope: LibraryScope) throws {
        let reference = value.reference
        let rows = try Row.fetchCursor(db, sql: """
            SELECT * FROM business_effects WHERE library=? AND object=? AND occurrence=? AND expected_content IS NULL
            AND target_kind IS NULL AND kind IN ('undo','redo') ORDER BY ordinal
            """, arguments: [scope.library.rawValue.uuidString, reference.task.object.rawValue.uuidString, reference.occurrence.rawValue.uuidString])
        var expected: [Int: OccurrenceFact] = [:]
        while let row = try rows.next() {
            let effect = try BusinessEffectRecord(row, scope: scope)
            guard let request = effect.request, let record = try TaskRequestRecord.read(request, in: db, scope: scope),
                  record.commitID == effect.commit, let command = effect.command, case .stateHistory(let edit) = record.request.mutation,
                  edit.reference == reference, let last = record.output.occurrence.facts.last, last.restoration == edit.restoration,
                  command.newRevision == record.output.occurrence.revision,
                  command.candidate.current == .occurrence(.init(occurrence: reference, revision: edit.context.expectedRevision)),
                  command.time == edit.time,
                  let original = try BusinessEffectLedger.read(edit.restoration.original, in: db, scope: scope),
                  original.kind == .taskState, original.id == command.candidate.source, original.id < effect.id,
                  expected.updateValue(last, forKey: record.output.occurrence.facts.count - 1) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        try addGroupProofs(for: reference, to: &expected, in: db, scope: scope)
        try require(value, expected: expected)
    }

    private static func addGroupProofs(for reference: OccurrenceRef, to facts: inout [Int: OccurrenceFact],
                                       in db: Database, scope: LibraryScope) throws {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT e.* FROM task_group_history_members m LEFT JOIN business_effects e
            ON e.library=m.library AND e.invocation=m.invocation AND e.request=m.request
            WHERE m.library=? AND m.task=? AND m.occurrence=? ORDER BY e.ordinal
            """, arguments: [scope.library.rawValue.uuidString, reference.task.object.rawValue.uuidString,
                              reference.occurrence.rawValue.uuidString])
        while let row = try rows.next() {
            guard (row["ordinal"] as Int64?) != nil else { throw TaskPersistenceError.corruptRecord }
            let effect = try BusinessEffectRecord(row, scope: scope)
            guard let request = effect.request,
                  let record = try TaskGroupHistoryRequestRecord.read(request, in: db, scope: scope) else {
                throw TaskPersistenceError.corruptRecord
            }
            try effect.requireTaskGroupControl(record)
            try TaskGroupHistoryMembers.require(record, in: db)
            guard let member = record.output.first(where: { $0.occurrence.reference == reference }),
                  let last = member.occurrence.facts.last,
                  let restoration = last.restoration,
                  let originalEffect = try BusinessEffectLedger.read(restoration.original, in: db, scope: scope),
                  originalEffect.kind == .taskGroup, originalEffect.id == effect.groupControl?.source, originalEffect.id < effect.id,
                  let original = try TaskGroupRequestRecord.read(restoration.original, in: db, scope: scope),
                  original.commit == originalEffect.commit,
                  record.command.candidate.root == original.output.root.task,
                  originalEffect.object == original.output.root.task,
                  record.command.candidate.members.map(\.current.occurrence) == original.output.changed.map(\.occurrence.reference),
                  let before = original.baseline.first(where: { $0.occurrence.reference == reference })?.occurrence.effectiveState,
                  let after = original.output.changed.first(where: { $0.occurrence.reference == reference })?.occurrence.effectiveState,
                  restoration.expected == (record.command.direction == .undo ? after : before),
                  restoration.restored == (record.command.direction == .undo ? before : after),
                  facts.updateValue(last, forKey: member.occurrence.facts.count - 1) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
}

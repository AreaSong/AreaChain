import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskGroupHistoryRequestRecord {
    let command: TaskGroupHistoryCommand
    let baseline: [TaskAggregateSnapshot]
    let output: [TaskAggregateSnapshot]
    let commit: CommitID
    let inputBytes: Data

    init(command: TaskGroupHistoryCommand, baseline: [TaskAggregateSnapshot], output: [TaskAggregateSnapshot]) throws {
        self.command = command; self.baseline = baseline; self.output = output
        commit = .init(rawValue: UUID())
        inputBytes = try TaskGroupCoding.encode(command)
        try validate()
    }

    init(_ row: Row, scope: LibraryScope) throws {
        inputBytes = row["input"]
        command = try TaskGroupCoding.history(from: inputBytes)
        baseline = try TaskGroupCoding.baselines(from: row["baseline"])
        output = try TaskGroupCoding.baselines(from: row["output"])
        guard let identity = row["commit_id"] as String? else { throw TaskPersistenceError.corruptRecord }
        commit = try .init(rawValue: ParentTopologyHistory.canonicalUUID(identity))
        try TaskGroupRequestRecord.checkRow(row, kind: .taskGroupHistory, reference: command.reference, scope: scope)
        try validate()
    }

    private func validate() throws {
        let targets = command.candidate.members.map(\.current.occurrence)
        guard !targets.isEmpty, Set(targets).count == targets.count, targets == command.edits.map(\.target),
              targets == baseline.map(\.occurrence.reference), targets == output.map(\.occurrence.reference),
              command.reference.library == command.candidate.root.library else { throw TaskPersistenceError.corruptRecord }
        let baselines = zip(baseline, command.candidate.members)
        for ((before, member), (after, edit)) in zip(baselines, zip(output, command.edits)) {
            guard before.definition.kind == .oneTime, !before.definition.isRecycled,
                  before.occurrence.reference.task.library == command.reference.library,
                  before.occurrence.revision == member.current.revision,
                  before.definition.lifecycle?.revision == member.lifecycle,
                  let restoration = after.occurrence.facts.last?.restoration else { throw TaskPersistenceError.corruptRecord }
            let value = try before.occurrence.restoringHistory(restoration, context: .init(
                expectedRevision: member.current.revision, newRevision: edit.newRevision), at: command.time).occurrence
            let expected = try TaskAggregateSnapshot(definition: before.definition, occurrence: value, document: before.document)
            guard try TaskAggregateCoding.encode(expected) == TaskAggregateCoding.encode(after) else { throw TaskPersistenceError.corruptRecord }
        }
    }

    func insert(in db: Database) throws {
        let ref = command.reference
        try TaskGroupRequestRecord.insertRow(ref, kind: .taskGroupHistory, input: inputBytes,
            baseline: TaskGroupCoding.encodeBaselines(baseline), output: TaskGroupCoding.encodeBaselines(output), commit: commit, in: db)
        try TaskGroupHistoryMembers.insert(self, in: db)
        try BusinessEffectLedger.recordTaskGroupHistory(command, commit: commit, in: db)
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try TaskGroupRequestRecord.row(ref, in: db) else { return nil }
        return try .init(row, scope: scope)
    }
}

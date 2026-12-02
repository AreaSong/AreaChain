import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore: TaskGroupPersistencePort {
    public func readTaskGroup(_ root: OccurrenceRef, cancellation: ContentSearchCancellation?) throws -> TaskGroupSnapshot {
        try scope.validate(root.task)
        return try taskGroupTransactions.read { db in
            try validateAggregateRead(db, cancellation: cancellation)
            return try taskGroup(root, in: db, cancellation: cancellation)
        }
    }

    public func commitTaskGroup(_ request: TaskGroupRequest, requiring selection: TaskListFilterSelection?,
                                cancellation: ContentSearchCancellation? = nil)
        throws -> CommitOutcome<TaskGroupResult> {
        guard request.reference.library == scope.library, request.snapshot.root.task.library == scope.library else {
            return .rejected(.scopeMismatch)
        }
        guard request.proposal.fact.source == .user else { return .rejected(.invalidInput) }
        if let selection {
            guard selection.reference == request.snapshot.root else { return .rejected(.requestIdentityMismatch) }
            guard selection.evidence.library == scope.library, selection.evidence.filter.isActive else { return .rejected(.invalidInput) }
        }
        let bytes = try TaskGroupCoding.encode(request)
        return try taskGroupTransaction(request.reference, cancellation: cancellation) { db, _ in
            if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .taskGroup {
                return .rejected(.requestIdentityMismatch)
            }
            if let old = try TaskGroupRequestRecord.read(request.reference, in: db, scope: scope) {
                return old.inputBytes == bytes ? old.outcome : .rejected(.requestIdentityMismatch)
            }
            guard try OCRStoreValidation.allowsCapture([request.reference], creating: [], in: db, scope: scope) else {
                return .rejected(.requestIdentityMismatch)
            }
            if let selection { try qualifyOneTimeTaskFilter(selection, in: db) }
            let current = try taskGroup(request.snapshot.root, in: db, cancellation: cancellation)
            guard try TaskGroupCoding.encode(.init(reference: request.reference, snapshot: current, proposal: request.proposal)) == bytes else {
                throw TaskGroupFailure.staleTree
            }
            return try writeTaskGroup(request, in: db, cancellation: cancellation)
        }
    }

    public func resolveTaskGroup(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskGroupResult>? {
        guard reference.library == scope.library else { return .rejected(.scopeMismatch) }
        return try taskGroupTransactions.read { db in
            try validateAggregateRead(db)
            if let kind = try LocalRequestLedger.kind(reference, in: db), kind != .taskGroup { return .rejected(.requestIdentityMismatch) }
            return try TaskGroupRequestRecord.read(reference, in: db, scope: scope)?.outcome
        }
    }

    func taskGroupTransaction<Value>(_ reference: CommitRequestRef, cancellation: ContentSearchCancellation?,
                                     apply: (Database, BusinessHistoryProjection) throws -> CommitOutcome<Value>)
        throws -> CommitOutcome<Value> {
        try taskGroupTransactions.commit(reference, cancellation: cancellation, rejection: aggregateRejection, apply: apply)
    }

    private func taskGroup(_ root: OccurrenceRef, in db: Database, cancellation: ContentSearchCancellation?) throws -> TaskGroupSnapshot {
        let graph = try TaskParentStore.state(db, scope: scope).current
        let library = scope.library.rawValue.uuidString
        let rows = try Row.fetchCursor(db, sql: """
            WITH RECURSIVE subtree(object, parent) AS (
                SELECT ?, NULL UNION
                SELECT links.child, links.parent FROM task_parent_links links
                JOIN subtree ON links.parent=subtree.object WHERE links.library=?
            )
            SELECT * FROM subtree
            """, arguments: [root.task.object.rawValue.uuidString, library])
        var nodes: [TaskGroupNode] = []
        while let row = try rows.next() {
            try cancellation?.check(); try Task.checkCancellation()
            let object = try ObjectRef(library: scope.library, object: .init(validating: row["object"]))
            let parent = try (row["parent"] as String?).map {
                try ObjectRef(library: scope.library, object: .init(validating: $0))
            }
            let definition: TaskDefinition
            do { definition = try TaskParentStore.eligible(object, in: db, permitsRecycled: parent != nil) }
            catch is TaskParentInputError { throw TaskGroupFailure.unsupportedRoot }
            guard let execution = try Row.fetchOne(db, sql: "SELECT * FROM occurrences WHERE library=? AND task=?",
                arguments: [library, object.object.rawValue.uuidString]) else { throw TaskGroupFailure.incompleteTree }
            let ref = try occurrenceReference(execution)
            guard parent != nil || ref == root else { throw TaskGroupFailure.unsupportedRoot }
            nodes.append(try .init(occurrence: TaskStoreRowValidation.occurrence(execution, reference: ref),
                parent: parent, lifecycle: definition.lifecycle))
        }
        return try .init(root: root, graphRevision: graph,
            nodes: nodes.sorted { $0.occurrence.reference.task.object.rawValue.uuidString < $1.occurrence.reference.task.object.rawValue.uuidString })
    }

    private func writeTaskGroup(_ request: TaskGroupRequest, in db: Database, cancellation: ContentSearchCancellation?)
        throws -> CommitOutcome<TaskGroupResult> {
        let plan = try request.prepared()
        var before: [TaskAggregateSnapshot] = [], after: [TaskAggregateSnapshot] = [], retained: [TaskOccurrence] = []
        for member in plan.preview.result.members {
            try cancellation?.check(); try Task.checkCancellation()
            switch member {
            case .retained(let value, _): retained.append(value)
            case .changed(let value, let updated):
                guard let baseline = try taskGroupReadback(value.reference, in: db), baseline.occurrence == value, !baseline.definition.isRecycled else {
                    throw TaskGroupFailure.staleTree
                }
                let output = try TaskAggregateSnapshot(definition: baseline.definition, occurrence: updated, document: baseline.document)
                before.append(baseline); after.append(output)
            }
        }
        guard let head = try Int64.fetchOne(db, sql: "SELECT business_head FROM store_scope") else {
            throw TaskPersistenceError.corruptRecord
        }
        let record = try TaskGroupRequestRecord(request: request, baseline: before,
            output: .init(root: request.snapshot.root, changed: after, retained: retained), observedHead: head)
        try writeTaskGroupMembers(before: before, after: after, in: db, cancellation: cancellation)
        try record.insert(in: db)
        if let commit = record.commit { return .committed(.init(request: request.reference, commit: commit, output: record.output)) }
        return record.outcome
    }

    func writeTaskGroupMembers(before: [TaskAggregateSnapshot], after: [TaskAggregateSnapshot], in db: Database,
                               cancellation: ContentSearchCancellation?) throws {
        guard before.count == after.count else { throw TaskPersistenceError.corruptRecord }
        for (old, new) in zip(before, after) {
            try cancellation?.check(); try Task.checkCancellation()
            try writeAggregate(new, replacing: old, in: db)
            try cancellation?.check()
            guard let saved = try taskGroupReadback(new.occurrence.reference, in: db),
                  try TaskAggregateCoding.encode(saved) == TaskAggregateCoding.encode(new) else { throw TaskPersistenceError.corruptRecord }
        }
    }

    /// 事务的前后全审会逐成员核对恢复事实。这里读回物理值供精确比较。
    func taskGroupReadback(_ ref: OccurrenceRef, in db: Database) throws -> TaskAggregateSnapshot? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM occurrences WHERE library=? AND task=? AND occurrence=?",
            arguments: keys(ref))
        guard let row, let definition = try definition(ref.task, in: db),
              let document = try document(.init(object: ref.task, kind: .taskDescription), in: db) else { return nil }
        return try .init(definition: definition, occurrence: TaskStoreRowValidation.occurrence(row, reference: ref), document: document)
    }
}

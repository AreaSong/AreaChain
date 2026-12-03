import ApplicationCore
import CoreContracts
import Domain
import GRDB

/// 用请求账本的顺序验证当时的范围，后来的归属变化不改变原请求。
struct TaskGroupTopologyReplay {
    private(set) var revision: ObjectRevision
    private var parents: [ObjectRef: ObjectRef] = [:]
    private var children: [ObjectRef: Set<ObjectRef>] = [:]

    init(revision: ObjectRevision) { self.revision = revision }

    func parent(of child: ObjectRef) -> ObjectRef? { parents[child] }

    mutating func advance(_ record: TaskParentRelationStep) throws {
        let child = record.baseline.child
        guard record.output.child == child, revision == record.baseline.revision, parents[child] == record.baseline.parent else {
            throw TaskPersistenceError.corruptRecord
        }
        if let before = record.baseline.parent {
            children[before]?.remove(child)
            if children[before]?.isEmpty == true { children[before] = nil }
        }
        if let next = record.output.parent { children[next, default: []].insert(child) }
        parents[child] = record.output.parent
        revision = record.output.revision
    }

    func require(_ snapshot: TaskGroupSnapshot, lifecycle: TaskLifecycleReplay, cancellation: ContentSearchCancellation?) throws {
        guard revision == snapshot.graphRevision else { throw TaskPersistenceError.corruptRecord }
        let nodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.occurrence.reference.task, $0) })
        var remaining = Set(nodes.keys)
        var stack: [(ObjectRef, ObjectRef?)] = [(snapshot.root.task, nil)]
        while let (object, parent) = stack.popLast() {
            try cancellation?.check()
            guard remaining.remove(object) != nil, let node = nodes[object], node.parent == parent else {
                throw TaskPersistenceError.corruptRecord
            }
            try lifecycle.requireStructuralNode(object, lifecycle: node.lifecycle)
            if let nested = children[object] { stack.append(contentsOf: nested.map { ($0, object) }) }
        }
        guard remaining.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }

    func requireRequest(_ row: Row, lifecycle: TaskLifecycleReplay, in db: Database, scope: LibraryScope,
                        cancellation: ContentSearchCancellation?) throws {
        if row["kind"] as String == "taskGroupHistory" {
            let record = try TaskGroupHistoryRequestRecord(row, scope: scope)
            for member in record.command.candidate.members {
                try cancellation?.check()
                try lifecycle.require(member.current.occurrence.task, witness: member.lifecycle)
            }
            try TaskGroupHistoryMembers.require(record, in: db)
            try requireTaskGroupRevisions(record.baseline + record.output, in: db, cancellation: cancellation)
        } else {
            let record = try TaskGroupRequestRecord(row, scope: scope)
            try require(record.request.snapshot, lifecycle: lifecycle, cancellation: cancellation)
            for node in record.request.snapshot.nodes {
                try cancellation?.check()
                try OccurrenceRevisionHistory.requireRecorded(node.occurrence, in: db)
            }
            try requireTaskGroupRevisions(record.baseline + record.output.changed, in: db, cancellation: cancellation)
        }
    }
}

func requireTaskGroupRevisions(_ values: [TaskAggregateSnapshot], in db: Database, cancellation: ContentSearchCancellation?) throws {
    for value in values {
        try cancellation?.check()
        try OccurrenceRevisionHistory.requireRecorded(value.occurrence, in: db)
        try ContentRevisionHistory.require(.definition, metadata: value.definition.reference, document: value.document, in: db)
        try CollectionStoreValidation.validateHistoryRoot(value.definition.reference.object, kind: "task", in: db)
    }
}

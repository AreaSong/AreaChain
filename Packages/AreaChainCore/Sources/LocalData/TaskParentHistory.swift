import ApplicationCore
import CoreContracts
import GRDB

struct TaskParentRelationStep {
    let baseline: TaskParentAssignment
    let output: TaskParentAssignment
}

extension TaskParentRequestRecord {
    var step: TaskParentRelationStep { .init(baseline: baseline, output: output) }
}

enum TaskParentHistory {
    static func checkedStep(_ row: Row, scope: LibraryScope, lifecycle: TaskLifecycleReplay) throws -> TaskParentRelationStep {
        if row["kind"] as String == LocalRequestKind.taskParentHistory.rawValue {
            let record = try TaskParentHistoryRequestRecord(row, scope: scope)
            try record.requireLifecycle(lifecycle)
            return record.step
        }
        let record = try TaskParentRequestRecord(row: row, scope: scope)
        try lifecycle.require(record.request.child, witness: record.request.childLifecycle)
        if let parent = record.request.parent { try lifecycle.require(parent, witness: record.request.parentLifecycle) }
        else if record.request.parentLifecycle != nil { throw TaskPersistenceError.corruptRecord }
        return record.step
    }

    static func validate(_ records: [TaskParentRelationStep], in db: Database, scope: LibraryScope,
                         cancellation: ContentSearchCancellation?) throws {
        let state = try TaskParentStore.state(db, scope: scope)
        let links = try TaskParentStore.links(db, scope: scope)
        let steps = records.map { record in
            ParentTopologyHistory.Step(child: record.baseline.child, previous: record.baseline.parent, parent: record.output.parent,
                before: record.baseline.revision, after: record.output.revision)
        }
        try ParentTopologyHistory.validate(steps, state: state, links: links.map { ($0.child, $0.parent) },
            nodes: Set(TaskParentStore.nodes(db, scope: scope)), cancellation: cancellation)
        for endpoint in Set(links.flatMap { [$0.parent, $0.child] }) {
            try cancellation?.check()
            _ = try TaskParentStore.eligible(endpoint, in: db, permitsRecycled: true)
        }
    }
}

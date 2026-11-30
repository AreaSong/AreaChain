import ApplicationCore
import CoreContracts
import GRDB

enum TaskParentHistory {
    static func validate(_ records: [TaskParentRequestRecord], in db: Database, scope: LibraryScope,
                         cancellation: ContentSearchCancellation?) throws {
        let state = try TaskParentStore.state(db, scope: scope)
        let links = try TaskParentStore.links(db, scope: scope)
        let steps = records.map { record in
            ParentTopologyHistory.Step(child: record.request.child, previous: record.baseline.parent, parent: record.request.parent,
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

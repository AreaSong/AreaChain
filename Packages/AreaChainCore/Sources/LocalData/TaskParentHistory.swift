import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum TaskParentHistory {
    static func validate(_ records: [TaskParentRequestRecord], in db: Database, scope: LibraryScope,
                         cancellation: ContentSearchCancellation?) throws {
        let state = try TaskParentStore.state(db, scope: scope)
        let actualLinks = try TaskParentStore.links(db, scope: scope)
        if records.isEmpty {
            guard actualLinks.isEmpty, state.initial == state.current else { throw TaskPersistenceError.corruptRecord }
            return
        }
        var writes: [ObjectRevision: TaskParentRequestRecord] = [:]
        var unchanged: [ObjectRevision: [TaskParentRequestRecord]] = [:]
        var issued: Set<ObjectRevision> = [state.initial]
        for record in records {
            try cancellation?.check()
            if record.commit == nil {
                unchanged[record.baseline.revision, default: []].append(record)
            } else {
                guard issued.insert(record.output.revision).inserted,
                      writes.updateValue(record, forKey: record.baseline.revision) == nil else {
                    throw TaskPersistenceError.corruptRecord
                }
            }
        }
        let nodes = try Set(TaskParentStore.nodes(db, scope: scope))
        var parents: [ObjectRef: ObjectRef] = [:]
        var revision = state.initial
        while true {
            try cancellation?.check()
            for record in unchanged.removeValue(forKey: revision) ?? [] {
                try validateBaseline(record, nodes: nodes, parents: parents)
            }
            guard let record = writes.removeValue(forKey: revision) else { break }
            try validateBaseline(record, nodes: nodes, parents: parents)
            try ForestIndex.changeParent(record.request.child, to: record.request.parent, nodes: nodes, parents: &parents)
            revision = record.output.revision
        }
        guard writes.isEmpty, unchanged.isEmpty, revision == state.current,
              parents.count == actualLinks.count,
              actualLinks.allSatisfy({ parents[$0.child] == $0.parent }) else { throw TaskPersistenceError.corruptRecord }
        let endpoints = Set(actualLinks.flatMap { [$0.parent, $0.child] })
        for endpoint in endpoints {
            try cancellation?.check()
            _ = try TaskParentStore.eligible(endpoint, in: db)
        }
    }

    private static func validateBaseline(_ record: TaskParentRequestRecord, nodes: Set<ObjectRef>,
                                         parents: [ObjectRef: ObjectRef]) throws {
        guard nodes.contains(record.request.child), parents[record.request.child] == record.baseline.parent else {
            throw TaskPersistenceError.corruptRecord
        }
    }
}

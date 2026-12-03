import ApplicationCore
import CoreContracts
import Domain

struct TaskParentBusinessHistory {
    private var originals: [Int64: TaskParentRequestRecord] = [:]
    private var graph: TaskGroupTopologyReplay?
    private var lifecycles: [ObjectRef: TaskDefinition.Lifecycle] = [:]

    mutating func observe(_ record: TaskParentRequestRecord, at ordinal: Int64) throws {
        guard record.commit != nil, record.baseline.parent != record.output.parent else { throw TaskPersistenceError.corruptRecord }
        if graph == nil { graph = .init(revision: record.baseline.revision) }
        try graph?.advance(record.step)
        originals[ordinal] = record
    }

    mutating func observe(_ record: TaskParentHistoryRequestRecord) throws {
        guard graph != nil else { throw TaskPersistenceError.corruptRecord }
        try graph?.advance(record.step)
    }

    mutating func observeLifecycle(_ definition: TaskDefinition) {
        lifecycles[definition.reference.object] = definition.lifecycle
    }

    func candidate(for event: BusinessHistoryEvent, head: Int64, direction: BusinessHistoryDirection) -> TaskParentHistoryCandidate? {
        guard let record = originals[event.id], let commit = record.commit, let graph,
              event.request == record.request.reference, event.commit == commit else { return nil }
        let child = record.output.child
        let expected = direction == .undo ? record.output.parent : record.baseline.parent
        let destination = direction == .undo ? record.baseline.parent : record.output.parent
        guard graph.parent(of: child) == expected, lifecycles[child]?.isRecycled != true else { return nil }
        return .init(head: head, source: event.id, sourceRequest: record.request.reference, sourceCommit: commit,
            assignment: .init(child: child, parent: expected, revision: graph.revision), destination: destination,
            childLifecycle: lifecycles[child], parentLifecycle: expected.flatMap { lifecycles[$0] },
            destinationLifecycle: destination.flatMap { lifecycles[$0] })
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 事项与集合使用同一图历史重放。端点生命周期的业务资格由各自仓储检查。
enum ParentTopologyHistory {
    static func canonicalUUID(_ value: String) throws -> UUID {
        guard let id = UUID(uuidString: value), id.uuidString == value else { throw TaskPersistenceError.corruptRecord }
        return id
    }

    struct Step {
        let child: ObjectRef
        let previous: ObjectRef?
        let parent: ObjectRef?
        let before: ObjectRevision
        let after: ObjectRevision
    }

    static func validate(_ steps: [Step], state: (initial: ObjectRevision, current: ObjectRevision),
                         links: [(child: ObjectRef, parent: ObjectRef)], nodes: @autoclosure () throws -> Set<ObjectRef>,
                         cancellation: ContentSearchCancellation?) throws {
        if steps.isEmpty {
            guard links.isEmpty, state.initial == state.current else { throw TaskPersistenceError.corruptRecord }
            return
        }
        var writes: [ObjectRevision: Step] = [:], unchanged: [ObjectRevision: [Step]] = [:]
        var issued: Set<ObjectRevision> = [state.initial]
        for step in steps {
            try cancellation?.check()
            if step.before == step.after { unchanged[step.before, default: []].append(step) }
            else {
                guard issued.insert(step.after).inserted, writes.updateValue(step, forKey: step.before) == nil else {
                    throw TaskPersistenceError.corruptRecord
                }
            }
        }
        let known = try nodes()
        var parents: [ObjectRef: ObjectRef] = [:], revision = state.initial
        while true {
            try cancellation?.check()
            for step in unchanged.removeValue(forKey: revision) ?? [] {
                try checkBaseline(step, known: known, parents: parents)
            }
            guard let step = writes.removeValue(forKey: revision) else { break }
            try checkBaseline(step, known: known, parents: parents)
            try ForestIndex.changeParent(step.child, to: step.parent, nodes: known, parents: &parents)
            revision = step.after
        }
        guard writes.isEmpty, unchanged.isEmpty, state.current == revision, links.count == parents.count,
              links.allSatisfy({ parents[$0.child] == $0.parent }) else { throw TaskPersistenceError.corruptRecord }
    }

    private static func checkBaseline(_ step: Step, known: Set<ObjectRef>, parents: [ObjectRef: ObjectRef]) throws {
        guard known.contains(step.child), parents[step.child] == step.previous else { throw TaskPersistenceError.corruptRecord }
    }
}

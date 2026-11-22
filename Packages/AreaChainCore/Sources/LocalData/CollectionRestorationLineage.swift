import ApplicationCore
import CoreContracts
import Domain

/// 同一对象的已提交变更必须组成一条从创建到当前头的完整路径。
struct CollectionRestorationLineage {
    private let lineage: ObjectRestorationLineage<ManualCollectionSnapshot>

    init?(current: ManualCollectionSnapshot, history: [CollectionStoredResult]) {
        guard !current.isDeleted, history.allSatisfy({ $0.commitID != nil }) else { return nil }
        let steps = history.map { result in
            let restored = if case .restore = result.request.mutation { true } else { false }
            return ObjectRestorationStep(baseline: result.baseline, output: result.output, restored: restored)
        }
        guard let lineage = ObjectRestorationLineage(current: current, steps: steps, reference: \.reference, recycled: \.isDeleted) else { return nil }
        self.lineage = lineage
    }

    func proves(from tombstone: ManualCollectionSnapshot) -> Bool { lineage.proves(tombstone, reference: \.reference) }
}

struct ObjectRestorationStep<Value: Equatable> {
    let baseline: Value?
    let output: Value
    let restored: Bool
}

struct ObjectRestorationLineage<Value: Equatable> {
    private let crossedTombstones: [ObjectRevisionRef: Value]

    init?(current: Value, steps: [ObjectRestorationStep<Value>], reference: KeyPath<Value, ObjectRevisionRef>, recycled: KeyPath<Value, Bool>) {
        let object = current[keyPath: reference].object
        var commits: [ObjectRevisionRef: ObjectRestorationStep<Value>] = [:]
        for step in steps {
            let output = step.output[keyPath: reference]
            guard output.object == object, commits.updateValue(step, forKey: output) == nil else { return nil }
        }
        var cursor = current
        var visited: Set<ObjectRevisionRef> = []
        var sawRestore = false
        var crossed: [ObjectRevisionRef: Value] = [:]
        while let entry = commits[cursor[keyPath: reference]] {
            let revision = cursor[keyPath: reference]
            guard entry.output == cursor, visited.insert(revision).inserted else { return nil }
            if cursor[keyPath: recycled], sawRestore { crossed[revision] = cursor }
            if entry.restored { sawRestore = true }
            guard let predecessor = entry.baseline else {
                // 还有未遍历的提交，意味着分叉或断开的历史。
                guard visited.count == commits.count else { return nil }
                crossedTombstones = crossed
                return
            }
            cursor = predecessor
        }
        return nil
    }

    func proves(_ tombstone: Value, reference: KeyPath<Value, ObjectRevisionRef>) -> Bool {
        crossedTombstones[tombstone[keyPath: reference]] == tombstone
    }
}

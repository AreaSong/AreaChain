import ApplicationCore
import CoreContracts
import Domain

/// 同一对象的已提交变更必须组成一条从创建到当前头的完整路径。
struct CollectionRestorationLineage {
    private let crossedTombstones: [ObjectRevisionRef: ManualCollectionSnapshot]

    init?(current: ManualCollectionSnapshot, history: [CollectionStoredResult]) {
        let object = current.reference.object
        guard !current.isDeleted else { return nil }
        var commits: [ObjectRevisionRef: CollectionStoredResult] = [:]
        for result in history {
            guard result.commitID != nil, result.output.reference.object == object,
                  commits.updateValue(result, forKey: result.output.reference) == nil else { return nil }
        }
        var cursor = current
        var visited: Set<ObjectRevisionRef> = []
        var sawRestore = false
        var crossed: [ObjectRevisionRef: ManualCollectionSnapshot] = [:]
        while let entry = commits[cursor.reference] {
            guard entry.output == cursor, visited.insert(cursor.reference).inserted else { return nil }
            if cursor.isDeleted, sawRestore { crossed[cursor.reference] = cursor }
            if case .restore = entry.request.mutation { sawRestore = true }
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

    func proves(from tombstone: ManualCollectionSnapshot) -> Bool {
        crossedTombstones[tombstone.reference] == tombstone
    }
}

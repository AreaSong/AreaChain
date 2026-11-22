import ApplicationCore
import CoreContracts
import Domain

/// 同一对象的已提交变更必须组成一条从创建到当前头的完整路径。
enum CollectionRestorationLineage {
    static func proves(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot,
                       history: [CollectionStoredResult]) -> Bool {
        let object = current.reference.object
        guard tombstone.isDeleted, !current.isDeleted, tombstone.reference.object == object else { return false }
        var commits: [ObjectRevisionRef: CollectionStoredResult] = [:]
        for result in history {
            guard result.commitID != nil, result.output.reference.object == object,
                  commits.updateValue(result, forKey: result.output.reference) == nil else { return false }
        }
        var cursor = current
        var visited: Set<ObjectRevisionRef> = []
        var sawRestore = false
        var crossedTombstone = false
        while let entry = commits[cursor.reference] {
            guard entry.output == cursor, visited.insert(cursor.reference).inserted else { return false }
            if cursor == tombstone { crossedTombstone = sawRestore }
            if case .restore = entry.request.mutation { sawRestore = true }
            guard let predecessor = entry.baseline else {
                // 还有未遍历的提交，意味着分叉或断开的历史。
                return crossedTombstone && visited.count == commits.count
            }
            cursor = predecessor
        }
        return false
    }
}

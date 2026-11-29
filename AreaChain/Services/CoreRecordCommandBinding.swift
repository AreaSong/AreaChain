import ApplicationCore
import CoreContracts
import Domain

extension CoreRecordSession {
    func commandRecycledTarget(_ word: CommandWord) throws -> RecordAggregateSnapshot {
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .lookup(.definition(let object)): return try recycling.read(.reference(object))
        case .lookup(.name(let name)): return try recycling.read(.name(name))
        default: throw CoreRecordFailure.invalidInput
        }
    }

    /// 恢复定位原请求，不要求创建对象已落库；禁止用同名对象替代未知结果的明确身份。
    func commandPendingTarget(_ word: CommandWord) throws -> ObjectRef {
        let object: ObjectRef
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .lookup(.definition(let reference)): object = reference
        case .current: object = editing ?? creator.document.baseline.owner.object
        default: throw CoreRecordFailure.invalidInput
        }
        guard pendingReferences.contains(object) else { throw CoreRecordFailure.invalidInput }
        return object
    }
    func commandTarget(_ word: CommandWord) throws -> RecordAggregateSnapshot {
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .lookup(.definition(let object)): return try readTarget(.reference(object))
        case .lookup(.name(let name)): return try readTarget(.name(name))
        case .current:
            guard let editing else { throw CoreRecordFailure.invalidInput }
            return try readTarget(.reference(editing))
        case .lookup(.occurrence), .selected: throw CoreRecordFailure.invalidInput
        }
    }

    /// 草稿操作定位本机会话，不因对象已删除/外部改名而让用户无法明确放弃唯一输入。
    func commandDraftTarget(_ word: CommandWord) throws -> ObjectRef {
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .current: return editing ?? creator.document.baseline.owner.object
        case .lookup(.definition(let object)):
            guard drafts[object] != nil || object == creator.document.baseline.owner.object else { throw CoreRecordFailure.invalidInput }
            return object
        case .lookup(.name(let name)):
            var matches = drafts.values.filter { $0.title == name || $0.baseline.metadata.title == name }
                .map { $0.baseline.metadata.reference.object }
            if !creator.title.isEmpty, creator.title == name { matches.append(creator.document.baseline.owner.object) }
            guard matches.count == 1, let first = matches.first else { throw CoreRecordFailure.invalidInput }
            return first
        case .lookup(.occurrence), .selected: throw CoreRecordFailure.invalidInput
        }
    }
}

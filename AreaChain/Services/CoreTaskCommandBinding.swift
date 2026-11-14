import ApplicationCore
import CoreContracts
import Domain

extension CoreTaskSession {
    /// 保留词法器的引号与引用信息；解析和领域冻结使用共享实现。
    func input(for step: BoundCommandStep) throws -> CoreTaskActionInput {
        var input = CoreTaskActionInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch values[0] {
            case .text(let value): input.fields[key] = value
            case .target(let word): input.target = try target(word)
            default: throw CoreTaskFailure.invalidInput
            }
        }
        return input
    }

    private func target(_ word: CommandWord) throws -> OccurrenceRef {
        let exact = !word.isQuoted && (word.value.hasPrefix("occ:") ||
            word.value == "@current" || word.value == "@selected")
        // 尚未读完时不能据当前页断言名称唯一；精确引用仍只能绑定实际读到的对象。
        guard nameResolutionComplete || exact else { throw CoreTaskFailure.invalidInput }
        let snapshot = try OccurrenceHierarchy(scope: .init(library: library), membershipRevision: .fresh(),
            coverage: nameResolutionComplete ? .complete : .incomplete, members: items.map(\.occurrence), links: [])
        let current = activeEditDraft.map { [TaskTargetCandidate.occurrence($0.baseline.occurrence)] } ?? []
        let resolver = CommandTargetResolver(snapshot: snapshot,
            context: .init(definitions: items.map(\.definition), current: current, selected: []))
        let selected = try FrozenOccurrenceSelection.freeze(resolver.resolve(word), in: snapshot.scope)
        guard selected.targets.count == 1, let target = selected.targets.first else { throw CoreTaskFailure.invalidInput }
        return target.reference
    }
}

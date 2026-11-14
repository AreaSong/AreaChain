import CoreContracts
import Domain
import Foundation

public struct CommandTargetContext: Equatable, Sendable {
    public let definitions: [TaskDefinition]
    public let current: [TaskTargetCandidate]
    public let selected: [TaskTargetCandidate]

    public init(definitions: [TaskDefinition], current: [TaskTargetCandidate] = [], selected: [TaskTargetCandidate] = []) {
        self.definitions = definitions; self.current = current; self.selected = selected
    }
}

/// 只在宿主提供的读快照内解析候选；调用方仍须冻结选择、校验覆盖与动作基数。
/// 名字、调用方上下文及 ID 都不证明访问资格。
public struct CommandTargetResolver {
    let snapshot: OccurrenceHierarchy
    let context: CommandTargetContext

    public init(snapshot: OccurrenceHierarchy, context: CommandTargetContext) {
        self.snapshot = snapshot; self.context = context
    }

    public static func classify(_ word: CommandWord, in scope: LibraryScope) throws -> CommandTargetSelection {
        if !word.isQuoted {
            if word.value == "@current" { return .current }
            if word.value == "@selected" { return .selected }
            if word.value.hasPrefix("occ:") {
                let ids = try parts(word.value, prefix: 4, count: 3)
                let object = ObjectRef(library: .init(rawValue: ids[0]), object: .init(rawValue: ids[1]))
                try scope.validate(object)
                return .lookup(.occurrence(.init(task: object, occurrence: .init(rawValue: ids[2]))))
            }
            if word.value.hasPrefix("id:") {
                let ids = try parts(word.value, prefix: 3, count: 2)
                let reference = ObjectRef(library: .init(rawValue: ids[0]), object: .init(rawValue: ids[1]))
                try scope.validate(reference)
                return .lookup(.definition(reference))
            }
        }
        return .lookup(.name(word.value))
    }

    public func resolve(_ word: CommandWord) throws -> [TaskTargetCandidate] {
        switch try Self.classify(word, in: snapshot.scope) {
        case .current: return try contextual(context.current, marker: word.value)
        case .selected: return try contextual(context.selected, marker: word.value)
        case .lookup(.occurrence(let reference)):
            guard let member = snapshot.members.first(where: { $0.reference == reference }) else {
                throw CommandIssue.missingTarget(word.value)
            }
            return [.occurrence(member)]
        case .lookup(.definition(let reference)):
            return [try definition(unique(context.definitions.filter { $0.reference.object == reference }, text: word.value))]
        case .lookup(.name(let name)):
            return [try definition(unique(context.definitions.filter { $0.title == name }, text: name))]
        }
    }

    private func contextual(_ candidates: [TaskTargetCandidate], marker: String) throws -> [TaskTargetCandidate] {
        guard !candidates.isEmpty else { throw CommandIssue.missingContext(marker) }
        return candidates
    }

    private static func parts(_ text: String, prefix: Int, count: Int) throws -> [UUID] {
        let parts = text.dropFirst(prefix).split(separator: "/", omittingEmptySubsequences: false)
        let ids = parts.compactMap { UUID(uuidString: String($0)) }
        guard parts.count == count, ids.count == count else { throw CommandIssue.invalidReference(text) }
        return ids
    }

    private func unique(_ definitions: [TaskDefinition], text: String) throws -> TaskDefinition {
        guard let first = definitions.first else { throw CommandIssue.missingTarget(text) }
        guard definitions.allSatisfy({ $0 == first }) else { throw CommandIssue.ambiguousTarget(text) }
        return first
    }

    private func definition(_ definition: TaskDefinition) throws -> TaskTargetCandidate {
        try snapshot.scope.validate(definition.reference.object)
        return .definition(definition, occurrences: snapshot.members.filter { $0.reference.task == definition.reference.object })
    }
}

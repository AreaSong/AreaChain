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

    public func resolve(_ word: CommandWord) throws -> [TaskTargetCandidate] {
        if !word.isQuoted {
            if word.value == "@current" { return try contextual(context.current, marker: word.value) }
            if word.value == "@selected" { return try contextual(context.selected, marker: word.value) }
            if word.value.hasPrefix("occ:") { return [try occurrence(word.value)] }
            if word.value.hasPrefix("id:") { return [try object(word.value)] }
        }
        let matches = context.definitions.filter { $0.title == word.value }
        return [try definition(unique(matches, text: word.value))]
    }

    private func contextual(_ candidates: [TaskTargetCandidate], marker: String) throws -> [TaskTargetCandidate] {
        guard !candidates.isEmpty else { throw CommandIssue.missingContext(marker) }
        return candidates
    }

    private func parts(_ text: String, prefix: Int, count: Int) throws -> [UUID] {
        let parts = text.dropFirst(prefix).split(separator: "/", omittingEmptySubsequences: false)
        let ids = parts.compactMap { UUID(uuidString: String($0)) }
        guard parts.count == count, ids.count == count else { throw CommandIssue.invalidReference(text) }
        return ids
    }

    private func occurrence(_ text: String) throws -> TaskTargetCandidate {
        let ids = try parts(text, prefix: 4, count: 3)
        let object = ObjectRef(library: .init(rawValue: ids[0]), object: .init(rawValue: ids[1]))
        try snapshot.scope.validate(object)
        let reference = OccurrenceRef(task: object, occurrence: .init(rawValue: ids[2]))
        guard let member = snapshot.members.first(where: { $0.reference == reference }) else {
            throw CommandIssue.missingTarget(text)
        }
        return .occurrence(member)
    }

    private func object(_ text: String) throws -> TaskTargetCandidate {
        let ids = try parts(text, prefix: 3, count: 2)
        let reference = ObjectRef(library: .init(rawValue: ids[0]), object: .init(rawValue: ids[1]))
        try snapshot.scope.validate(reference)
        return try definition(unique(context.definitions.filter { $0.reference.object == reference }, text: text))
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

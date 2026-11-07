import CoreContracts

public enum ContentObjectKind: Hashable, Sendable {
    case note, bookmark, resource, tag, collection, workflow
}

/// 类型由读取端验证后提供；这份快照不授予访问，也不能充当数据库类型注册表。
public struct ContentObjectSnapshot: Hashable, Sendable {
    public let reference: ObjectRevisionRef
    public let kind: ContentObjectKind

    public init(reference: ObjectRevisionRef, kind: ContentObjectKind) {
        self.reference = reference
        self.kind = kind
    }
}

public enum TaskTargetCandidate: Equatable, Sendable {
    case definition(TaskDefinition, occurrences: [TaskOccurrence])
    case occurrence(TaskOccurrence)
    case other(ContentObjectSnapshot)
}

public enum TaskTargetSelectionError: Error, Equatable, Sendable {
    case emptySelection
    case inapplicableObject(ObjectRef, ContentObjectKind)
    case ambiguousDefinition(ObjectRef)
    case missingOccurrence(ObjectRef)
    case wrongDefinition(OccurrenceRef, expected: ObjectRef)
    case conflictingOccurrence(OccurrenceRef)
}

public struct FrozenOccurrenceSelection: Equatable, Sendable {
    public let targets: [TaskOccurrence]

    /// 数组是冻结的值快照，不保留会随查询、午夜或页面改变的动态选择器。
    public static func freeze(_ candidates: [TaskTargetCandidate], in scope: LibraryScope) throws -> Self {
        guard !candidates.isEmpty else { throw TaskTargetSelectionError.emptySelection }
        var targets: [TaskOccurrence] = []
        for candidate in candidates { targets.append(try resolve(candidate, in: scope)) }
        return Self(targets: try unique(targets))
    }

    private static func unique(_ occurrences: [TaskOccurrence]) throws -> [TaskOccurrence] {
        var targets: [TaskOccurrence] = []
        var seen: [OccurrenceRef: TaskOccurrence] = [:]
        for occurrence in occurrences {
            if let previous = seen[occurrence.reference] {
                guard previous == occurrence else {
                    throw TaskTargetSelectionError.conflictingOccurrence(occurrence.reference)
                }
                continue
            }
            seen[occurrence.reference] = occurrence
            targets.append(occurrence)
        }
        return targets
    }

    private static func resolve(_ candidate: TaskTargetCandidate, in scope: LibraryScope) throws -> TaskOccurrence {
        switch candidate {
        case .other(let object):
            try scope.validate(object.reference.object)
            throw TaskTargetSelectionError.inapplicableObject(object.reference.object, object.kind)
        case .occurrence(let occurrence):
            try scope.validate(occurrence.reference.task)
            return occurrence
        case .definition(let definition, let occurrences):
            let object = definition.reference.object
            try scope.validate(object)
            guard definition.kind == .oneTime else { throw TaskTargetSelectionError.ambiguousDefinition(object) }
            let distinct = try unique(occurrences)
            guard !distinct.isEmpty else { throw TaskTargetSelectionError.missingOccurrence(object) }
            guard distinct.count == 1 else { throw TaskTargetSelectionError.ambiguousDefinition(object) }
            let occurrence = distinct[0]
            try scope.validate(occurrence.reference.task)
            guard occurrence.reference.task == object else {
                throw TaskTargetSelectionError.wrongDefinition(occurrence.reference, expected: object)
            }
            return occurrence
        }
    }
}

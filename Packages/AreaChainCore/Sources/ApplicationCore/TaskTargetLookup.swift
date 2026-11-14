import CoreContracts

/// 已解析的同库目标定位；不携带界面分页状态或访问资格。
public enum TaskTargetLookup: Equatable, Sendable {
    case occurrence(OccurrenceRef)
    case definition(ObjectRef)
    case name(String)
}

/// 上下文标记由宿主冻结实际引用；不能将标记文本回退成名称。
public enum CommandTargetSelection: Equatable, Sendable {
    case lookup(TaskTargetLookup)
    case current
    case selected
}

public enum TaskTargetLookupError: Error, Equatable, Sendable {
    case missingTarget, ambiguousName, ambiguousDefinition
}

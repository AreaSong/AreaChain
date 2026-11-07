import CoreContracts
import Domain

/// 此值是输入快照的准备结果，不是服务管理句柄、授权凭据或已耐久提交的事实。
public struct PreparedOccurrenceCompletion: Equatable, Sendable {
    public let action: ActionDefinition
    public let targets: [TaskOccurrence]
    public let membershipRevision: ObjectRevision
    public let extent: CompletionSelectionExtent
    public let coverage: MembershipCoverage
    public let preview: [OccurrenceMutation]
    let proposal: CompletionProposal
    let scope: LibraryScope
}

public struct PreparedGroupCompletion: Equatable, Sendable {
    public let action: ActionDefinition
    public let frozen: GroupCompletionPlan
    public let preview: GroupCompletionOutcome
    let proposal: CompletionProposal
}

public enum CompletionPreparation: Equatable, Sendable {
    case occurrences(Preparation<PreparedOccurrenceCompletion>)
    case group(Preparation<PreparedGroupCompletion>)
}

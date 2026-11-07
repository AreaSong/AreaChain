import CoreContracts
import Domain

public enum CompletionSelectionExtent: Equatable, Sendable {
    case explicitTargets, allKnown, allMatching
}

/// 修订与事实时间是候选业务值，既不证明当前访问资格，也不建立调用/提交身份。
public struct CompletionProposal: Equatable, Sendable {
    public let edits: [GroupCompletionEdit]
    public let fact: OccurrenceFactInput

    public init(edits: [GroupCompletionEdit], fact: OccurrenceFactInput) {
        self.edits = edits
        self.fact = fact
    }
}

public struct CompleteOccurrencesInput: Equatable, Sendable {
    public let candidates: [TaskTargetCandidate]
    public let extent: CompletionSelectionExtent
    public let expectedMembershipRevision: ObjectRevision
    public let proposal: CompletionProposal

    public init(candidates: [TaskTargetCandidate], extent: CompletionSelectionExtent,
                expectedMembershipRevision: ObjectRevision, proposal: CompletionProposal) {
        self.candidates = candidates
        self.extent = extent
        self.expectedMembershipRevision = expectedMembershipRevision
        self.proposal = proposal
    }
}

public struct CompleteGroupInput: Equatable, Sendable {
    public let root: TaskTargetCandidate
    public let expectedMembershipRevision: ObjectRevision
    public let proposal: CompletionProposal

    public init(root: TaskTargetCandidate, expectedMembershipRevision: ObjectRevision, proposal: CompletionProposal) {
        self.root = root
        self.expectedMembershipRevision = expectedMembershipRevision
        self.proposal = proposal
    }
}

public enum CompletionDraft: Equatable, Sendable {
    case occurrences(IntentDraft<CompleteOccurrencesAction>)
    case group(IntentDraft<CompleteGroupAction>)
}

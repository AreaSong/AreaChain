import CoreContracts

/// 当前有效投影。未知完成时刻是实际事实，区别于未完成时没有完成事实。
public struct OccurrenceEffectiveState: Hashable, Sendable {
    public let state: OccurrenceState
    public let completion: OccurrenceFactInput?

    package init(state: OccurrenceState, completion: OccurrenceFactInput?) {
        self.state = state; self.completion = completion
    }
}

public struct OccurrenceHistoryRestoration: Hashable, Sendable {
    public let original: CommitRequestRef
    public let expected: OccurrenceEffectiveState
    public let restored: OccurrenceEffectiveState

    package init(original: CommitRequestRef, expected: OccurrenceEffectiveState, restored: OccurrenceEffectiveState) {
        self.original = original; self.expected = expected; self.restored = restored
    }

    func validate(from current: OccurrenceEffectiveState, reference: OccurrenceRef, allowsSkipping: Bool) throws {
        guard original.library == reference.task.library, expected == current, expected != restored,
              (restored.state == .completed) == (restored.completion != nil), allowsSkipping || restored.state != .skipped else {
            throw DomainValidation.invalidTransition(from: current.state, command: .historyRestore)
        }
        let pair = (expected.state, restored.state)
        switch pair {
        case (.completed, .pending), (.pending, .completed), (.completed, .inProgress), (.inProgress, .completed),
             (.pending, .skipped), (.skipped, .pending), (.pending, .cancelled), (.cancelled, .pending),
             (.pending, .inProgress), (.inProgress, .pending), (.skipped, .inProgress), (.inProgress, .skipped),
             (.cancelled, .inProgress), (.inProgress, .cancelled): break
        default: throw DomainValidation.invalidTransition(from: current.state, command: .historyRestore)
        }
    }
}

extension TaskOccurrence {
    public var effectiveState: OccurrenceEffectiveState {
        if let restoration = facts.last?.restoration { return restoration.restored }
        return .init(state: state, completion: state == .completed ? facts.last?.time : nil)
    }

    /// 同库历史事务负责核对原操作身份和业务头，领域只验证并追加合法恢复事实。
    package func restoringHistory(_ change: OccurrenceHistoryRestoration, context: OccurrenceEditContext,
                                  at time: Instant) throws -> OccurrenceMutation {
        try validate(context, changing: true)
        try change.validate(from: effectiveState, reference: reference, allowsSkipping: allowsSkipping)
        var result = self
        result.revision = context.newRevision
        result.state = change.restored.state
        result.facts.append(.init(command: .historyRestore, time: .init(occurredAt: .known(time), recordedAt: time, source: .user),
            restoration: change))
        return .changed(result)
    }
}

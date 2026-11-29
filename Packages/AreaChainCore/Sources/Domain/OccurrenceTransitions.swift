import CoreContracts

public extension OccurrenceCommand {
    func resultingState(from state: OccurrenceState, allowsSkipping: Bool) throws -> OccurrenceState {
        try OccurrenceTransitions.destination(from: state, allowsSkipping: allowsSkipping, command: self)
    }
}

extension TaskOccurrence {
    /// 只转换本次执行；调用方必须为整组操作显式冻结并逐个检查目标。
    public func applying(_ command: OccurrenceCommand, context: OccurrenceEditContext,
                         fact: OccurrenceFactInput) throws -> OccurrenceMutation {
        try validate(context, changing: false)
        let next = try command.resultingState(from: state, allowsSkipping: allowsSkipping)
        guard next != state else { return .noChange(self) }
        try validate(context, changing: true)
        var result = self
        result.state = next
        result.revision = context.newRevision
        result.facts.append(OccurrenceFact(command: command, time: fact))
        return .changed(result)
    }

    public func rescheduling(to plan: OccurrencePlan, context: OccurrenceEditContext) throws -> OccurrenceMutation {
        try replacingTiming(timing.replacingPlan(plan), context: context)
    }

    public func updatingTiming(_ patch: OccurrenceTimingPatch, context: OccurrenceEditContext) throws -> OccurrenceMutation {
        try replacingTiming(patch.applying(to: timing), context: context)
    }

    public func restoringSchedule(_ schedule: OccurrenceSchedule, context: OccurrenceEditContext) throws -> OccurrenceMutation {
        try replacingTiming(.init(plan: schedule.plan, deadline: schedule.deadline, reminders: timing.reminders), context: context)
    }

    public func updatingReminders(_ reminders: [Instant], context: OccurrenceEditContext) throws -> OccurrenceMutation {
        try replacingTiming(.init(plan: timing.plan, deadline: timing.deadline, reminders: reminders), context: context)
    }

    private func replacingTiming(_ replacement: OccurrenceTiming, context: OccurrenceEditContext) throws -> OccurrenceMutation {
        try validate(context, changing: false)
        if case .unresolved = replacement.plan, recurrence?.origin.plan != replacement.plan {
            throw TaskRecurrenceValidation.invalidSlot
        }
        guard replacement != timing else { return .noChange(self) }
        try validate(context, changing: true)
        var result = self
        result.timing = replacement
        if let recurrence {
            result.recurrence = .init(origin: recurrence.origin, application: recurrence.application, manuallyAdjusted: true,
                explicitlyFixed: recurrence.explicitlyFixed)
        }
        result.revision = context.newRevision
        return .changed(result)
    }
}

/// 修改与快照校验共用合法性判断；校验不会重新生成业务事实。
enum OccurrenceTransitions {
    static func destination(from state: OccurrenceState, allowsSkipping: Bool,
                            command: OccurrenceCommand) throws -> OccurrenceState {
        switch (command, state) {
        case (.start, .pending), (.start, .inProgress): return .inProgress
        case (.complete, .pending), (.complete, .inProgress), (.complete, .completed): return .completed
        case (.cancel, .pending), (.cancel, .inProgress), (.cancel, .cancelled): return .cancelled
        case (.skip, .pending), (.skip, .inProgress), (.skip, .skipped):
            guard allowsSkipping else { throw DomainValidation.skippingNotAllowed }
            return .skipped
        case (.reopen, .completed), (.reopen, .skipped), (.reopen, .cancelled), (.reopen, .pending): return .pending
        default: throw DomainValidation.invalidTransition(from: state, command: command)
        }
    }
}

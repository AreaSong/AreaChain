import CoreContracts

public enum OccurrenceSnapshotValidation: Error, Equatable, Sendable {
    case referenceMismatch, skippingNotAllowed, missingStateFact, stateFactMismatch
    case invalidHistory(Int), redundantFact(Int)
    case invalidRecurrence
}

/// 当前值与保留事实的显式快照；它不声明持久化编码，也不是提交或授权凭据。
public struct OccurrenceSnapshot: Equatable, Sendable {
    public struct Fact: Equatable, Sendable {
        public let command: OccurrenceCommand
        public let time: OccurrenceFactInput
        public let restoration: OccurrenceHistoryRestoration?

        public init(command: OccurrenceCommand, time: OccurrenceFactInput) {
            self.init(command: command, time: time, restoration: nil)
        }

        package init(command: OccurrenceCommand, time: OccurrenceFactInput, restoration: OccurrenceHistoryRestoration?) {
            self.command = command; self.time = time; self.restoration = restoration
        }
    }

    public let reference: OccurrenceRef
    public let definitionRevision: ObjectRevisionRef
    public let allowsSkipping: Bool
    public let revision: ObjectRevision
    public let timing: OccurrenceTiming
    public let state: OccurrenceState
    public let facts: [Fact]
    public let recurrence: TaskOccurrenceRecurrence?

    public init(reference: OccurrenceRef, definitionRevision: ObjectRevisionRef, allowsSkipping: Bool,
                revision: ObjectRevision, timing: OccurrenceTiming, state: OccurrenceState, facts: [Fact],
                recurrence: TaskOccurrenceRecurrence? = nil) {
        self.reference = reference; self.definitionRevision = definitionRevision; self.allowsSkipping = allowsSkipping
        self.revision = revision; self.timing = timing; self.state = state; self.facts = facts
        self.recurrence = recurrence
    }

    func validate() throws {
        guard reference.task == definitionRevision.object else { throw OccurrenceSnapshotValidation.referenceMismatch }
        if case .unresolved = timing.plan, recurrence?.origin.plan != timing.plan { throw OccurrenceSnapshotValidation.invalidRecurrence }
        if let recurrence, !recurrence.manuallyAdjusted, timing.plan != recurrence.origin.plan {
            throw OccurrenceSnapshotValidation.invalidRecurrence
        }
        guard allowsSkipping || (state != .skipped && !facts.contains { $0.command == .skip }) else {
            throw OccurrenceSnapshotValidation.skippingNotAllowed
        }
        guard !facts.isEmpty else {
            if state != .pending { throw OccurrenceSnapshotValidation.missingStateFact }
            return
        }
        // 只校验此版本事实序列的合法性；不执行 applying 或重建任何时间、修订和事实。
        var checked = OccurrenceEffectiveState(state: .pending, completion: nil)
        for (index, fact) in facts.enumerated() {
            if let restoration = fact.restoration {
                guard fact.command == .historyRestore, fact.time.source == .user, fact.time.occurredAt == .known(fact.time.recordedAt) else {
                    throw OccurrenceSnapshotValidation.invalidHistory(index)
                }
                do { try restoration.validate(from: checked, reference: reference, allowsSkipping: allowsSkipping) }
                catch { throw OccurrenceSnapshotValidation.invalidHistory(index) }
                checked = restoration.restored
                continue
            }
            let next: OccurrenceState
            do { next = try OccurrenceTransitions.destination(from: checked.state, allowsSkipping: allowsSkipping, command: fact.command) }
            catch { throw OccurrenceSnapshotValidation.invalidHistory(index) }
            guard next != checked.state else { throw OccurrenceSnapshotValidation.redundantFact(index) }
            checked = .init(state: next, completion: next == .completed ? fact.time : nil)
        }
        guard checked.state == state else { throw OccurrenceSnapshotValidation.stateFactMismatch }
    }
}

extension TaskOccurrence {
    public var snapshot: OccurrenceSnapshot {
        OccurrenceSnapshot(reference: reference, definitionRevision: definitionRevision, allowsSkipping: allowsSkipping,
            revision: revision, timing: timing, state: state,
            facts: facts.map { .init(command: $0.command, time: $0.time, restoration: $0.restoration) }, recurrence: recurrence)
    }

    public init(restoring snapshot: OccurrenceSnapshot) throws {
        try snapshot.validate()
        reference = snapshot.reference; definitionRevision = snapshot.definitionRevision; allowsSkipping = snapshot.allowsSkipping
        recurrence = snapshot.recurrence
        revision = snapshot.revision; timing = snapshot.timing; state = snapshot.state
        facts = snapshot.facts.map { OccurrenceFact(command: $0.command, time: $0.time, restoration: $0.restoration) }
    }
}

import CoreContracts
import Domain

public struct TaskRecurrenceHead: Equatable, Sendable {
    public let task: ObjectRef
    public let commit: CommitID
    public let rule: TaskRecurrenceRule
    public let availability: TaskDefinition.Availability
    package let ordinal: Int
    package let boundary: RecurrenceCoordinate?
    package let activeApplication: Int?
    public let lifecycleRevision: ObjectRevision?

    package init(task: ObjectRef, commit: CommitID, rule: TaskRecurrenceRule, availability: TaskDefinition.Availability,
                 ordinal: Int, boundary: RecurrenceCoordinate?, activeApplication: Int?, lifecycleRevision: ObjectRevision? = nil) {
        self.task = task
        self.commit = commit
        self.rule = rule
        self.availability = availability
        self.ordinal = ordinal
        self.boundary = boundary
        self.activeApplication = activeApplication
        self.lifecycleRevision = lifecycleRevision
    }

    package init(creation: CommitReceipt<TaskRecurrenceDefinition>) {
        self.init(task: creation.output.definition.reference.object, commit: creation.commit, rule: creation.output.rule,
            availability: .active, ordinal: 0, boundary: nil, activeApplication: 0)
    }
}

public struct TaskRecurrenceChange: Equatable, Sendable {
    public enum Edit: Equatable, Sendable { case replace(TaskRecurrenceRule), pause, resume, end }
    public enum NewTrackStart: Equatable, Sendable { case civilDay(CivilDate, PlanningTimeZone), instant(Instant) }

    public let reference: CommitRequestRef
    public let task: ObjectRef
    public let expected: CommitID
    public let boundary: TaskRecurrenceSlotKey
    public let edit: Edit
    public let newTrackStart: NewTrackStart?
    public let lifecycleRevision: ObjectRevision?

    public init(reference: CommitRequestRef, task: ObjectRef, expected: CommitID, boundary: TaskRecurrenceSlotKey, edit: Edit,
                newTrackStart: NewTrackStart? = nil, lifecycleRevision: ObjectRevision? = nil) throws {
        try LibraryScope(library: reference.library).validate(task)
        self.reference = reference
        self.task = task
        self.expected = expected
        self.boundary = boundary
        self.edit = edit
        self.newTrackStart = newTrackStart
        self.lifecycleRevision = lifecycleRevision
    }

    public func accepts(_ receipt: CommitReceipt<TaskRecurrenceHead>, from baseline: TaskRecurrenceHead) -> Bool {
        guard receipt.request == reference, receipt.commit == receipt.output.commit else { return false }
        return (try? TaskRecurrenceChangePolicy.apply(self, to: baseline, commit: receipt.commit, evidence: .recorded)) == receipt.output
    }
}

package enum TaskRecurrenceChangePolicy {
    package enum Evidence { case newSubmission, recorded }

    package static func apply(_ command: TaskRecurrenceChange, to before: TaskRecurrenceHead, commit: CommitID,
                              evidence: Evidence = .newSubmission) throws
        -> TaskRecurrenceHead {
        guard command.task == before.task, command.expected == before.commit, before.availability != .ended,
              command.boundary.track == before.rule.track, before.ordinal < Int.max else {
            throw DomainValidation.staleRevision
        }
        let coordinate = command.boundary.coordinate
        guard before.rule.acceptsBoundary(coordinate), before.boundary.map({ $0.atOrBefore(coordinate) }) ?? true else {
            throw TaskRecurrenceValidation.invalidBoundary
        }
        if case .replace = command.edit {} else if command.newTrackStart != nil { throw TaskRecurrenceValidation.invalidBoundary }
        let ordinal = before.ordinal + 1
        switch command.edit {
        case .pause:
            guard before.availability == .active else { throw TaskRecurrenceValidation.invalidBoundary }
            return head(before.rule, .paused, boundary: coordinate, active: nil)
        case .resume:
            guard before.availability == .paused else { throw TaskRecurrenceValidation.invalidBoundary }
            return head(before.rule, .active, boundary: coordinate, active: ordinal)
        case .end:
            return head(before.rule, .ended, boundary: coordinate, active: nil)
        case .replace(let rule):
            let continuation = preservesTrack(from: before.rule, to: rule)
            guard rule.revision != before.rule.revision, continuation == (rule.track == before.rule.track),
                  continuation == (command.newTrackStart == nil) else {
                throw TaskRecurrenceValidation.invalidBoundary
            }
            let first = try command.newTrackStart.map {
                try startNewTrack($0, rule: rule, after: coordinate, from: before.rule, evidence: evidence)
            } ?? coordinate
            return head(rule, before.availability, boundary: first,
                active: before.availability == .active ? ordinal : nil)
        }

        func head(_ rule: TaskRecurrenceRule, _ availability: TaskDefinition.Availability, boundary: RecurrenceCoordinate?,
                  active: Int?) -> TaskRecurrenceHead {
            .init(task: before.task, commit: commit, rule: rule, availability: availability, ordinal: ordinal,
                boundary: boundary, activeApplication: active)
        }
    }

    static func preservesTrack(from old: TaskRecurrenceRule, to new: TaskRecurrenceRule) -> Bool {
        switch (old.schedule, new.schedule) {
        case (.calendar, .calendar): true
        case (.elapsed(let oldAnchor, let oldPeriod, _), .elapsed(let newAnchor, let newPeriod, _)):
            oldAnchor == newAnchor && oldPeriod == newPeriod
        default: false
        }
    }

    private static func startNewTrack(_ start: TaskRecurrenceChange.NewTrackStart, rule: TaskRecurrenceRule,
                                      after boundary: RecurrenceCoordinate, from prior: TaskRecurrenceRule, evidence: Evidence) throws
        -> RecurrenceCoordinate {
        switch (rule.schedule, start) {
        case (.elapsed(let anchor, let period, _), .instant(let lower)):
            switch boundary {
            case .civil(let day):
                if case .newSubmission = evidence, try prior.originalDay(of: lower) < day {
                    throw TaskRecurrenceValidation.invalidBoundary
                }
            case .elapsed(let index):
                guard let cut = try prior.originalInstant(at: index), lower >= cut else { throw TaskRecurrenceValidation.invalidBoundary }
            }
            return try .elapsed(TaskRecurrenceRule.elapsedIndex(atOrAfter: lower, anchor: anchor, period: period))
        case (.calendar(let anchor, _, _), .civilDay(let day, let zone)):
            guard zone == rule.timeZone, case .elapsed(let index) = boundary, let cut = try prior.originalInstant(at: index) else {
                throw TaskRecurrenceValidation.invalidBoundary
            }
            if case .newSubmission = evidence {
                let cutDay = try rule.originalDay(of: cut)
                if day == cutDay {
                    let selected = try OccurrencePlanDay(day: day, zone: zone)
                    guard selected.instantSpans.first.map({ $0.lowerBound >= cut }) == true else {
                        throw TaskRecurrenceValidation.invalidBoundary
                    }
                } else if day < cutDay { throw TaskRecurrenceValidation.invalidBoundary }
            }
            return .civil(max(anchor, day))
        default: throw TaskRecurrenceValidation.invalidBoundary
        }
    }
}

extension TaskRecurrenceRule {
    public func sharesRecurrenceTrack(with replacement: TaskRecurrenceRule) -> Bool {
        TaskRecurrenceChangePolicy.preservesTrack(from: self, to: replacement)
    }
}

extension RecurrenceCoordinate {
    package func atOrBefore(_ other: Self) -> Bool {
        switch (self, other) {
        case (.civil(let left), .civil(let right)): left <= right
        case (.elapsed(let left), .elapsed(let right)): left <= right
        default: false
        }
    }
}

private extension TaskRecurrenceRule {
    func acceptsBoundary(_ coordinate: RecurrenceCoordinate) -> Bool {
        switch (schedule, coordinate) {
        case (.calendar(let anchor, _, _), .civil(let day)): anchor <= day
        case (.elapsed, .elapsed): true
        default: false
        }
    }
}

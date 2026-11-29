import Foundation

/// 查询视图决定要覆盖的原始坐标区间。派生不创建执行，也不发放物理修订。
public enum RecurrenceCoordinateRange: Hashable, Sendable {
    case civil(CivilDateInterval)
    case elapsed(Range<Instant>)
}

public struct TaskRecurrenceDerivationPage: Equatable, Sendable {
    public let slots: [DerivedTaskRecurrenceSlot]
    public let inspected: Int
    /// 有后续位置时，这次覆盖尚未完整，即使当前页没有命中。
    public let next: RecurrenceCoordinate?
}

extension TaskRecurrenceRule {
    public static let maximumDerivationWork = 2_000

    public func derive(_ range: RecurrenceCoordinateRange, after: RecurrenceCoordinate? = nil,
                       workLimit: Int) throws -> TaskRecurrenceDerivationPage {
        guard (1...Self.maximumDerivationWork).contains(workLimit) else { throw TaskRecurrenceValidation.workBudget }
        switch (schedule, range) {
        case (.calendar(let anchor, _, _), .civil(let dates)):
            return try civilPage(anchor: anchor, dates: dates, after: after, workLimit: workLimit)
        case (.elapsed(let anchor, let period, _), .elapsed(let times)):
            return try elapsedPage(anchor: anchor, period: period, times: times, after: after, workLimit: workLimit)
        default: throw TaskRecurrenceValidation.invalidSlot
        }
    }

    private func civilPage(anchor: CivilDate, dates: CivilDateInterval, after: RecurrenceCoordinate?,
                           workLimit: Int) throws -> TaskRecurrenceDerivationPage {
        let upper: CivilDate
        if case .civilDay(let end) = endExclusive { upper = min(end, dates.endExclusive) }
        else { upper = dates.endExclusive }
        let lower = max(anchor, dates.start)
        var cursor = lower
        if let after {
            guard case .civil(let previous) = after, lower <= previous, previous < upper else {
                throw TaskRecurrenceValidation.invalidBoundary
            }
            cursor = try previous.nextDay()
        }
        var slots: [DerivedTaskRecurrenceSlot] = []
        var inspected = 0
        var last: RecurrenceCoordinate?
        while cursor < upper, inspected < workLimit {
            let coordinate = RecurrenceCoordinate.civil(cursor)
            if let value = try slot(at: coordinate) { slots.append(value) }
            inspected += 1
            last = coordinate
            cursor = try cursor.nextDay()
        }
        return .init(slots: slots, inspected: inspected, next: cursor < upper ? last : nil)
    }

    private func elapsedPage(anchor: Instant, period: Int, times: Range<Instant>, after: RecurrenceCoordinate?,
                             workLimit: Int) throws -> TaskRecurrenceDerivationPage {
        let upper: Instant
        if case .instant(let end) = endExclusive { upper = min(end, times.upperBound) }
        else { upper = times.upperBound }
        let lower = max(anchor, times.lowerBound)
        guard lower < upper else { return .init(slots: [], inspected: 0, next: nil) }
        var ordinal = try Self.elapsedIndex(atOrAfter: lower, anchor: anchor, period: period)
        if let after {
            guard case .elapsed(let previous) = after, previous >= ordinal, previous < UInt64.max,
                  try Self.elapsedInstant(anchor: anchor, period: period, ordinal: previous) < upper else {
                throw TaskRecurrenceValidation.invalidBoundary
            }
            ordinal = previous + 1
        }
        var slots: [DerivedTaskRecurrenceSlot] = []
        var inspected = 0
        var last: RecurrenceCoordinate?
        let stop = try Self.elapsedIndex(atOrAfter: upper, anchor: anchor, period: period)
        while ordinal < stop, inspected < workLimit {
            let coordinate = RecurrenceCoordinate.elapsed(ordinal)
            if let value = try slot(at: coordinate) { slots.append(value) }
            inspected += 1
            last = coordinate
            ordinal += 1
        }
        return .init(slots: slots, inspected: inspected, next: ordinal < stop ? last : nil)
    }

    package static func elapsedIndex(atOrAfter instant: Instant, anchor: Instant, period: Int) throws -> UInt64 {
        let distance = instant.value.timeIntervalSince(anchor.value)
        guard distance > 0 else { return 0 }
        guard let approximation = UInt64(exactly: ceil(distance / TimeInterval(period))) else {
            throw TaskRecurrenceValidation.invalidSlot
        }
        if approximation > 0, try elapsedInstant(anchor: anchor, period: period, ordinal: approximation - 1) >= instant {
            return approximation - 1
        }
        if try elapsedInstant(anchor: anchor, period: period, ordinal: approximation) < instant {
            guard approximation < UInt64.max else { throw TaskRecurrenceValidation.invalidSlot }
            return approximation + 1
        }
        return approximation
    }
}

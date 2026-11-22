import ApplicationCore
import Domain
import Foundation

enum CoreTaskTimingInput {
    private static let planKeys = ["plan-start", "plan-end", "plan-zone"]
    private static let deadlineKeys = ["deadline-date", "deadline-zone", "deadline-at"]
    static let clearPlan = "clear-plan"
    static let clearDeadline = "clear-deadline"
    static let clearKeys = [clearPlan, clearDeadline]

    static func parameters(allowsClear: Bool) -> [CommandParameter] {
        let values = (planKeys + deadlineKeys).map { CommandParameter(key: $0, type: .text) }
        return allowsClear ? values + clearKeys.map { CommandParameter(key: $0, type: .boolean) } : values
    }

    static func patch(_ fields: [String: String]) throws -> OccurrenceTimingPatch {
        do { return try .init(plan: plan(fields), deadline: deadline(fields)) }
        catch { throw CoreTaskFailure.invalidTiming }
    }

    private static func plan(_ fields: [String: String]) throws -> OccurrenceTimingPatch.Plan {
        let setsInterval = planKeys.contains { fields[$0] != nil }
        if fields[clearPlan] == "true" {
            guard !setsInterval else { throw CoreTaskFailure.invalidTiming }
            return .clear
        }
        guard setsInterval else { return .keep }
        guard let start = fields["plan-start"], let end = fields["plan-end"], let zone = fields["plan-zone"] else {
            throw CoreTaskFailure.invalidTiming
        }
        return try .set(PlannedInterval(start: instant(start), endExclusive: instant(end), timeZone: PlanningTimeZone(zone)))
    }

    private static func deadline(_ fields: [String: String]) throws -> OccurrenceTimingPatch.Deadline {
        let setsDeadline = deadlineKeys.contains { fields[$0] != nil }
        if fields[clearDeadline] == "true" {
            guard !setsDeadline else { throw CoreTaskFailure.invalidTiming }
            return .clear
        }
        guard setsDeadline else { return .keep }
        if let absolute = fields["deadline-at"] {
            guard fields["deadline-date"] == nil, fields["deadline-zone"] == nil else { throw CoreTaskFailure.invalidTiming }
            return try .set(.instant(instant(absolute)))
        }
        guard let day = fields["deadline-date"], let zone = fields["deadline-zone"] else {
            throw CoreTaskFailure.invalidTiming
        }
        return try .set(.date(CoreRecordDates.explicitDay(day), timeZone: PlanningTimeZone(zone)))
    }

    private static func instant(_ raw: String) throws -> Instant {
        // 偏移决定绝对时刻，计划归属时区只用于原业务显示。
        let pattern = #"[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,3})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])"#
        guard raw.range(of: pattern, options: .regularExpression) == raw.startIndex..<raw.endIndex,
              let parsed = ExportDates.parseISO8601(raw) else { throw CoreTaskFailure.invalidTiming }
        _ = try CoreRecordDates.explicitDay(String(raw.prefix(10)))
        return try Instant(parsed)
    }
}

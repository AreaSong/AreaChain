import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskRecurrenceApplication: Equatable {
    let ordinal: Int
    let rule: TaskRecurrenceRule
    let first: RecurrenceCoordinate?
    var end: RecurrenceCoordinate?

    func contains(_ coordinate: RecurrenceCoordinate) -> Bool {
        (first?.atOrBefore(coordinate) ?? true)
            && (end.map { coordinate != $0 && coordinate.atOrBefore($0) } ?? true)
    }

    func clip(_ range: RecurrenceCoordinateRange) throws -> RecurrenceCoordinateRange? {
        switch (range, rule.schedule) {
        case (.civil(let dates), .calendar):
            let lower = max(dates.start, try civil(first) ?? dates.start)
            let upper = min(dates.endExclusive, try civil(end) ?? dates.endExclusive)
            return lower < upper ? try .civil(.init(start: lower, endExclusive: upper)) : nil
        case (.elapsed(let times), .elapsed(let anchor, let period, _)):
            let lower = max(times.lowerBound, try instant(first, anchor: anchor, period: period) ?? times.lowerBound)
            let upper = min(times.upperBound, try instant(end, anchor: anchor, period: period) ?? times.upperBound)
            return lower < upper ? .elapsed(lower..<upper) : nil
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    private func civil(_ value: RecurrenceCoordinate?) throws -> CivilDate? {
        switch value {
        case .civil(let day): return day
        case nil: return nil
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    private func instant(_ value: RecurrenceCoordinate?, anchor: Instant, period: Int) throws -> Instant? {
        switch value {
        case .elapsed(let ordinal): return try TaskRecurrenceRule.elapsedInstant(anchor: anchor, period: period, ordinal: ordinal)
        case nil: return nil
        default: throw TaskPersistenceError.corruptRecord
        }
    }
}

extension TaskRecurrenceRows {
    static func insertRule(_ rule: TaskRecurrenceRule, task: ObjectRef, ordinal: Int, request: CommitRequestRef, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO task_recurrence_rules(library,task,revision,track,ordinal,invocation,request,payload) VALUES (?,?,?,?,?,?,?,?)
            """, arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString, rule.revision.rawValue.uuidString,
                rule.track.rawValue.uuidString, ordinal, request.invocation.rawValue.uuidString, request.request.rawValue.uuidString,
                TaskRecurrenceCoding.encode(rule)])
    }

    static func insertChange(_ command: TaskRecurrenceChange, before: TaskRecurrenceHead, after: TaskRecurrenceHead, in db: Database) throws {
        let ref = command.reference, task = command.task
        let library = ref.library.rawValue.uuidString, object = task.object.rawValue.uuidString
        let invocation = ref.invocation.rawValue.uuidString, request = ref.request.rawValue.uuidString
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'taskRecurrenceChange',?,?,?,?)
            """, arguments: [library, invocation, request, TaskRecurrenceCoding.encode(command), TaskRecurrenceCoding.encode(before),
                TaskRecurrenceCoding.encode(after), after.commit.rawValue.uuidString])
        try db.execute(sql: """
            INSERT INTO task_recurrence_changes(library,task,ordinal,invocation,request) VALUES (?,?,?,?,?)
            """, arguments: [library, object, after.ordinal, invocation, request])
        if case .replace(let rule) = command.edit { try insertRule(rule, task: task, ordinal: after.ordinal, request: ref, in: db) }
        if let prior = before.activeApplication {
            try db.execute(sql: """
                UPDATE task_recurrence_applications SET end_exclusive=? WHERE library=? AND task=? AND ordinal=? AND end_exclusive IS NULL
                """, arguments: [TaskRecurrenceCoding.encode(command.boundary.coordinate), library, object, prior])
            guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
        }
        if let next = after.activeApplication {
            try writeApplication(.init(ordinal: next, rule: after.rule, first: after.boundary, end: nil), task: task, in: db)
        }
    }

    static func writeApplication(_ value: TaskRecurrenceApplication, task: ObjectRef, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO task_recurrence_applications(library,task,ordinal,rule_revision,first,end_exclusive) VALUES (?,?,?,?,?,?)
            """, arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString,
                value.ordinal, value.rule.revision.rawValue.uuidString, value.first.map(TaskRecurrenceCoding.encode),
                value.end.map(TaskRecurrenceCoding.encode)])
    }

    static func application(_ row: Row) throws -> TaskRecurrenceApplication {
        let first: Data? = row["first"], end: Data? = row["end_exclusive"]
        return try .init(ordinal: row["application"], rule: rule(row), first: first.map(TaskRecurrenceCoding.position),
            end: end.map(TaskRecurrenceCoding.position))
    }

    static let applications = """
        SELECT r.*, a.ordinal AS application, a.first, a.end_exclusive
        FROM task_recurrence_applications a JOIN task_recurrence_rules r
        ON r.library=a.library AND r.task=a.task AND r.revision=a.rule_revision
        """

    static func application(_ ordinal: Int, task: ObjectRef, in db: Database) throws -> TaskRecurrenceApplication? {
        guard let row = try Row.fetchOne(db, sql: applications + " WHERE a.library=? AND a.task=? AND a.ordinal=?",
            arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString, ordinal]) else { return nil }
        return try application(row)
    }

    static func change(_ row: Row, scope: LibraryScope) throws
        -> (command: TaskRecurrenceChange, before: TaskRecurrenceHead, after: TaskRecurrenceHead) {
        let command = try TaskRecurrenceCoding.change(from: row["input"]), ref = command.reference
        guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
              row["kind"] as String == "taskRecurrenceChange", row["capture_parent"] as String? == nil else {
            throw TaskPersistenceError.corruptRecord
        }
        let before = try TaskRecurrenceCoding.head(from: row["baseline"]), after = try TaskRecurrenceCoding.head(from: row["output"])
        guard row["commit_id"] as String == after.commit.rawValue.uuidString,
              try TaskRecurrenceChangePolicy.apply(command, to: before, commit: after.commit, evidence: .recorded) == after else {
            throw TaskPersistenceError.corruptRecord
        }
        return (command, before, after)
    }

    static func head(_ task: ObjectRef, in db: Database, scope: LibraryScope) throws -> TaskRecurrenceHead? {
        let args: StatementArguments = [task.library.rawValue.uuidString, task.object.rawValue.uuidString]
        if let row = try Row.fetchOne(db, sql: """
            SELECT q.* FROM task_recurrence_changes e JOIN requests q USING(library,invocation,request)
            WHERE e.library=? AND e.task=? ORDER BY e.ordinal DESC LIMIT 1
            """, arguments: args) { return try change(row, scope: scope).after }
        guard let row = try Row.fetchOne(db, sql: """
            SELECT q.* FROM task_recurrence_rules r JOIN requests q USING(library,invocation,request)
            WHERE r.library=? AND r.task=? AND r.ordinal=0
            """, arguments: args) else { return nil }
        return try .init(creation: creation(row, in: db, scope: scope))
    }
}

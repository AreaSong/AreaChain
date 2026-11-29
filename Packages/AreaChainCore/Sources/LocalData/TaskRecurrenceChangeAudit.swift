import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum TaskRecurrenceChangeAudit {
    static func validate(_ creation: CommitReceipt<TaskRecurrenceDefinition>, in db: Database, scope: LibraryScope,
                         cancellation: ContentSearchCancellation?) throws {
        var head = TaskRecurrenceHead(creation: creation)
        let task = head.task
        var rules = [0: (rule: head.rule, source: creation.request)]
        var applications = [0: TaskRecurrenceApplication(ordinal: 0, rule: head.rule, first: nil, end: nil)]
        var tracks: Set<RecurrenceTrackID> = [head.rule.track]
        let keys: StatementArguments = [task.library.rawValue.uuidString, task.object.rawValue.uuidString]
        let changes = try Row.fetchCursor(db, sql: """
            SELECT q.*, c.ordinal AS event_ordinal FROM task_recurrence_changes c JOIN requests q USING(library,invocation,request)
            WHERE c.library=? AND c.task=? ORDER BY c.ordinal
            """, arguments: keys)
        while let row = try changes.next() {
            try cancellation?.check()
            let effect = try TaskRecurrenceRows.change(row, scope: scope)
            guard effect.before == head, effect.after.ordinal == row["event_ordinal"] as Int else {
                throw TaskPersistenceError.corruptRecord
            }
            if case .replace(let rule) = effect.command.edit {
                if rule.track != head.rule.track, !tracks.insert(rule.track).inserted { throw TaskPersistenceError.corruptRecord }
                rules[effect.after.ordinal] = (rule, effect.command.reference)
            }
            if let prior = head.activeApplication {
                guard applications[prior] != nil, applications[prior]?.end == nil else { throw TaskPersistenceError.corruptRecord }
                applications[prior]?.end = effect.command.boundary.coordinate
            }
            head = effect.after
            if let opened = head.activeApplication {
                guard applications[opened] == nil else { throw TaskPersistenceError.corruptRecord }
                applications[opened] = .init(ordinal: opened, rule: head.rule, first: head.boundary, end: nil)
            }
        }
        let storedRules = try Row.fetchCursor(db, sql: "SELECT * FROM task_recurrence_rules WHERE library=? AND task=?", arguments: keys)
        while let row = try storedRules.next() {
            try cancellation?.check()
            guard let expected = rules.removeValue(forKey: row["ordinal"]), try TaskRecurrenceRows.rule(row) == expected.rule,
                  row["invocation"] as String == expected.source.invocation.rawValue.uuidString,
                  row["request"] as String == expected.source.request.rawValue.uuidString else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        let storedApplications = try Row.fetchCursor(db,
            sql: TaskRecurrenceRows.applications + " WHERE a.library=? AND a.task=?", arguments: keys)
        while let row = try storedApplications.next() {
            try cancellation?.check()
            let value = try TaskRecurrenceRows.application(row)
            guard applications.removeValue(forKey: value.ordinal) == value else { throw TaskPersistenceError.corruptRecord }
        }
        guard rules.isEmpty, applications.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }
}

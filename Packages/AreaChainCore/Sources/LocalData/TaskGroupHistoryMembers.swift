import ApplicationCore
import CoreContracts
import GRDB

/// 索引指向原历史请求。它不拥有成员请求或独立回执。
enum TaskGroupHistoryMembers {
    static let table = "task_group_history_members"
    static let schema = """
        CREATE TABLE \(table) (
            library TEXT NOT NULL, task TEXT NOT NULL, occurrence TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL,
            PRIMARY KEY(library,task,occurrence,invocation,request),
            FOREIGN KEY(library,invocation,request) REFERENCES requests(library,invocation,request),
            FOREIGN KEY(library,task,occurrence) REFERENCES occurrences(library,task,occurrence))
        """

    static let indexName = "task_group_history_request"
    static let indexSQL = """
        CREATE INDEX task_group_history_request ON task_group_history_members(library,invocation,request)
        """

    static func insert(_ record: TaskGroupHistoryRequestRecord, in db: Database) throws {
        let reference = record.command.reference
        for member in record.command.candidate.members {
            try Task.checkCancellation()
            let occurrence = member.current.occurrence
            try db.execute(sql: "INSERT INTO task_group_history_members VALUES (?,?,?,?,?)", arguments: [
                reference.library.rawValue.uuidString, occurrence.task.object.rawValue.uuidString, occurrence.occurrence.rawValue.uuidString,
                reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString])
        }
    }

    static func require(_ record: TaskGroupHistoryRequestRecord, in db: Database) throws {
        let ref = record.command.reference
        let rows = try Row.fetchAll(db, sql: """
            SELECT task,occurrence FROM task_group_history_members WHERE library=? AND invocation=? AND request=?
            """, arguments: BookmarkOfflineRows.key(ref))
        let actual = try rows.map { row in
            try OccurrenceRef(task: .init(library: ref.library, object: .init(validating: row["task"])),
                occurrence: .init(validating: row["occurrence"]))
        }
        guard actual.count == record.command.candidate.members.count,
              Set(actual) == Set(record.command.candidate.members.map(\.current.occurrence)) else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    static func validateOwners(_ db: Database) throws {
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM task_group_history_members m LEFT JOIN requests r
            ON r.library=m.library AND r.invocation=m.invocation AND r.request=m.request
            WHERE r.kind IS NULL OR r.kind!='taskGroupHistory' LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
    }
}

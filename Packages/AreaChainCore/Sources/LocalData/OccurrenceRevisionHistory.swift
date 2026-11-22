import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

/// 原子记录每次实际发布的执行修订；primitive 与聚合入口共享同一保留规则。
enum OccurrenceRevisionHistory {
    static func reserve(_ occurrence: TaskOccurrence, in db: Database) throws {
        let arguments = keys(occurrence)
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM occurrence_revisions WHERE library=? AND task=? AND occurrence=? AND revision=?
            """, arguments: arguments) == nil else { throw TaskPersistenceError.staleRevision }
        try db.execute(sql: "INSERT INTO occurrence_revisions(library,task,occurrence,revision) VALUES (?,?,?,?)",
            arguments: arguments)
    }

    static func requireRecorded(_ occurrence: TaskOccurrence, in db: Database) throws {
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM occurrence_revisions WHERE library=? AND task=? AND occurrence=? AND revision=?
            """, arguments: keys(occurrence)) == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM occurrences o WHERE NOT EXISTS (
                SELECT 1 FROM occurrence_revisions r WHERE r.library=o.library AND r.task=o.task
                AND r.occurrence=o.occurrence AND r.revision=o.revision)
            LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
        let rows = try Row.fetchCursor(db, sql: "SELECT library, task, occurrence, revision FROM occurrence_revisions")
        while let row = try rows.next() {
            try cancellation?.check()
            guard row["library"] as String == scope.library.rawValue.uuidString,
                  [row["task"] as String, row["occurrence"] as String, row["revision"] as String]
                    .allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    private static func keys(_ occurrence: TaskOccurrence) -> StatementArguments {
        let reference = occurrence.reference
        return [reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString,
                reference.occurrence.rawValue.uuidString, occurrence.revision.rawValue.uuidString]
    }
}

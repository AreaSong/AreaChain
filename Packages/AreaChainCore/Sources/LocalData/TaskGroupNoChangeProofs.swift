import ApplicationCore
import CoreContracts
import GRDB

/// 无业务效果的整组请求仍占账本位置。原始执行写入携带其发生时的请求前缀。
struct TaskGroupNoChangeProofs {
    private let cursor: RowCursor
    private var next: (ordinal: Int64, record: TaskGroupRequestRecord)?
    private var cutoff: Int64 = 0
    private let maximumRequest: Int64

    init(in db: Database) throws {
        cursor = try Row.fetchCursor(db, sql: """
            SELECT rowid AS sequence,* FROM requests WHERE kind='taskGroup' AND commit_id IS NULL ORDER BY rowid
            """)
        maximumRequest = try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(rowid),0) FROM requests") ?? 0
    }

    mutating func beforeEffect(primitiveCutoff: Int64?, previousRequest: Int64, request: Int64,
                               projection: BusinessHistoryProjection, scope: LibraryScope,
                               cancellation: ContentSearchCancellation?) throws {
        if let primitiveCutoff {
            guard primitiveCutoff >= cutoff, primitiveCutoff >= previousRequest, primitiveCutoff <= maximumRequest else {
                throw TaskPersistenceError.corruptRecord
            }
            cutoff = primitiveCutoff
            try verify(through: cutoff, projection: projection, scope: scope, cancellation: cancellation)
        } else if request > previousRequest {
            guard request > cutoff, request <= maximumRequest else { throw TaskPersistenceError.corruptRecord }
            try verify(through: request - 1, projection: projection, scope: scope, cancellation: cancellation)
            cutoff = request
        }
    }

    mutating func finish(projection: BusinessHistoryProjection, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        try verify(through: maximumRequest, projection: projection, scope: scope, cancellation: cancellation)
    }

    private mutating func verify(through ordinal: Int64, projection: BusinessHistoryProjection, scope: LibraryScope,
                                 cancellation: ContentSearchCancellation?) throws {
        while true {
            try cancellation?.check()
            if next == nil, let row = try cursor.next() {
                next = try (row["sequence"], TaskGroupRequestRecord(row, scope: scope))
            }
            guard let next, next.ordinal <= ordinal else { return }
            guard next.record.observedHead == Int64(projection.count) else { throw TaskPersistenceError.corruptRecord }
            try projection.requireGroupOccurrences(next.record)
            self.next = nil
        }
    }
}

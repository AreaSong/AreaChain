import ApplicationCore
import CoreContracts
import GRDB

/// 无业务效果的请求仍有原账本位置。原始写入记录其发生时的请求前缀。
struct TaskNoChangeProofs {
    private enum Record {
        case group(TaskGroupRequestRecord)
        case parent(TaskParentRequestRecord)

        init(_ row: Row, scope: LibraryScope) throws {
            if row["kind"] as String == LocalRequestKind.taskParent.rawValue {
                self = try .parent(TaskParentRequestRecord(row: row, scope: scope))
            } else {
                self = try .group(TaskGroupRequestRecord(row, scope: scope))
            }
        }

        func verify(at projection: BusinessHistoryProjection) throws {
            let current = Int64(projection.count)
            switch self {
            case .group(let record):
                guard record.observedHead == current else { throw TaskPersistenceError.corruptRecord }
                try projection.requireGroupOccurrences(record)
            case .parent(let record):
                guard record.observedHead == current else { throw TaskPersistenceError.corruptRecord }
                try projection.requireTaskParentEndpoints(record)
            }
        }
    }

    private let cursor: RowCursor
    private var next: (ordinal: Int64, record: Record)?
    private var cutoff: Int64 = 0
    private let maximumRequest: Int64

    init(in db: Database) throws {
        cursor = try Row.fetchCursor(db, sql: """
            SELECT rowid AS sequence,* FROM requests
            WHERE kind IN ('taskGroup','taskParent') AND commit_id IS NULL ORDER BY rowid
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
                next = try (row["sequence"], Record(row, scope: scope))
            }
            guard let next, next.ordinal <= ordinal else { return }
            try next.record.verify(at: projection)
            self.next = nil
        }
    }
}

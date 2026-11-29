import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum TaskCaptureRows {
    static let tables = ["task_captures", "task_capture_children"]
    static let schema = [
        """
        CREATE TABLE task_captures (
            ordinal INTEGER PRIMARY KEY CHECK(ordinal > 0), library TEXT NOT NULL, invocation TEXT NOT NULL,
            request TEXT NOT NULL, input BLOB NOT NULL, task_commit TEXT NOT NULL,
            UNIQUE(library,invocation,request), UNIQUE(library,task_commit),
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE task_capture_children (
            library TEXT NOT NULL, invocation TEXT NOT NULL, capture_request TEXT NOT NULL, child_request TEXT NOT NULL,
            issued INTEGER NOT NULL CHECK(issued IN (0,1)), PRIMARY KEY(library,invocation,child_request),
            FOREIGN KEY(library,invocation,capture_request) REFERENCES task_captures(library,invocation,request))
        """
    ]

    static func kind(_ ref: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
        let key = BookmarkOfflineRows.key(ref)
        if try Row.fetchOne(db, sql: "SELECT 1 FROM task_captures WHERE library=? AND invocation=? AND request=?", arguments: key) != nil {
            return .taskCapture
        }
        if try Row.fetchOne(db, sql: "SELECT 1 FROM task_capture_children WHERE library=? AND invocation=? AND child_request=?", arguments: key) != nil {
            return .captureChild
        }
        return nil
    }

    static func row(_ ref: CommitRequestRef, in db: Database) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT * FROM task_captures WHERE library=? AND invocation=? AND request=?",
                         arguments: BookmarkOfflineRows.key(ref))
    }

    static func insert(
        _ request: LocalTaskCaptureRequest, input: Data, result: TaskCaptureResult, in db: Database
    ) throws {
        let ref = request.reference, key = BookmarkOfflineRows.key(ref)
        guard let head = try Int64.fetchOne(db, sql: "SELECT capture_head FROM store_scope"), head < Int64.max else {
            throw TaskPersistenceError.corruptRecord
        }
        try db.execute(sql: """
            INSERT INTO task_captures (library,invocation,request,ordinal,input,task_commit) VALUES (?,?,?,?,?,?)
            """, arguments: key + [head + 1, input, result.task.commit.rawValue.uuidString])
        let issued = Set([result.task.request.request] + result.tags.flatMap {
            [$0.creation?.request.request, $0.attachment.request.request].compactMap { $0 }
        })
        for id in request.childIDs {
            let committed = issued.contains(id)
            try db.execute(sql: "INSERT INTO task_capture_children VALUES (?,?,?,?,?)",
                           arguments: key + [id.rawValue.uuidString, committed])
            if committed {
                try db.execute(sql: """
                    UPDATE requests SET capture_parent=? WHERE library=? AND invocation=? AND request=? AND capture_parent IS NULL
                    """, arguments: [ref.request.rawValue.uuidString] + BookmarkOfflineRows.key(request.child(id)))
                guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
            }
        }
        try db.execute(sql: "UPDATE store_scope SET capture_head=? WHERE library=? AND capture_head=?",
                       arguments: [head + 1, ref.library.rawValue.uuidString, head])
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        guard try Row.fetchOne(db, sql: """
            SELECT 1 FROM requests r
            LEFT JOIN task_capture_children c ON c.library=r.library AND c.invocation=r.invocation AND c.child_request=r.request
            WHERE (r.capture_parent IS NOT NULL AND (c.issued IS NOT 1 OR c.capture_request IS NOT r.capture_parent))
               OR (c.issued=1 AND r.capture_parent IS NOT c.capture_request) LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM task_captures ORDER BY ordinal")
        var ordinal: Int64 = 0
        while let row = try cursor.next() {
            try cancellation?.check()
            guard ordinal < Int64.max, row["ordinal"] as Int64 == ordinal + 1 else { throw TaskPersistenceError.corruptRecord }
            ordinal += 1
            _ = try receipt(row, scope: scope, in: db)
        }
        guard try Int64.fetchOne(db, sql: "SELECT capture_head FROM store_scope") == ordinal else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    static func receipt(_ row: Row, scope: LibraryScope, in db: Database) throws -> CommitReceipt<TaskCaptureResult> {
        let request = try TaskCaptureCoding.request(from: row["input"])
        let ref = request.reference
        guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
              try LocalRequestLedger.recordedKind(ref, in: db) == nil,
              try !LocalRequestLedger.reservedBeforeCapture(ref, in: db) else { throw TaskPersistenceError.corruptRecord }
        let issued = try childIssuance(request, in: db)
        let taskRef = request.child(request.taskRequest)
        guard let task = try TaskRequestRecord.read(taskRef, in: db, scope: scope), let commit = task.commitID,
              row["task_commit"] as String == commit.rawValue.uuidString, task.baseline == nil,
              try TaskAggregateCoding.encode(task.request) == TaskAggregateCoding.encode(request.taskCreation) else {
            throw TaskPersistenceError.corruptRecord
        }
        var expected = Set([request.taskRequest])
        var order = [taskRef]
        let tags = try request.effectiveTags().map { draft in
            let result = try tagResult(draft, request: request, created: issued.contains(draft.createRequest), in: db)
            if let creation = result.creation {
                expected.insert(draft.createRequest)
                order.append(creation.request)
            }
            expected.insert(draft.linkRequest)
            order.append(result.attachment.request)
            return result
        }
        guard issued == expected else { throw TaskPersistenceError.corruptRecord }
        try validateOrder(order, in: db)
        return .init(request: ref, commit: commit, output: .init(task: .init(request: taskRef, commit: commit, output: task.output), tags: tags))
    }

    private static func childIssuance(_ request: LocalTaskCaptureRequest, in db: Database) throws -> Set<CommitRequestID> {
        let rows = try Row.fetchAll(db, sql: """
            SELECT child_request, issued FROM task_capture_children WHERE library=? AND invocation=? AND capture_request=?
            """, arguments: BookmarkOfflineRows.key(request.reference))
        var ids = Set(request.childIDs)
        var issued = Set<CommitRequestID>()
        for row in rows {
            let id = try CommitRequestID(rawValue: ParentTopologyHistory.canonicalUUID(row["child_request"]))
            let ref = request.child(id), recorded = try LocalRequestLedger.recordedKind(ref, in: db)
            let wasIssued: Bool = row["issued"]
            guard ids.remove(id) != nil, (recorded != nil) == wasIssued, try self.row(ref, in: db) == nil,
                  try !LocalRequestLedger.reservedBeforeCapture(ref, in: db) else { throw TaskPersistenceError.corruptRecord }
            if wasIssued { issued.insert(id) }
        }
        guard ids.isEmpty else { throw TaskPersistenceError.corruptRecord }
        return issued
    }

    private static func tagResult(
        _ draft: TaskCaptureTagDraft, request: LocalTaskCaptureRequest, created: Bool, in db: Database
    ) throws -> TaskCaptureTagResult {
        let scope = LibraryScope(library: request.reference.library)
        let linkRef = request.child(draft.linkRequest)
        guard let link = try TagRequestRecord.read(linkRef, in: db, scope: scope), let commit = link.commit,
              !link.output.tag.isRecycled, link.output.tag.key == LibraryTag.key(for: draft.name),
              link.baseline == .init(tag: link.output.tag),
              try TagCoding.encode(link.request) == TagCoding.encode(request.attachment(draft, tag: link.output.tag)) else {
            throw TaskPersistenceError.corruptRecord
        }
        let attachment = CommitReceipt(request: linkRef, commit: commit, output: link.output)
        guard created else { return .init(creation: nil, attachment: attachment) }
        let createRef = request.child(draft.createRequest)
        let candidate = try LibraryTag(reference: draft.candidate, name: draft.name)
        guard let create = try TagRequestRecord.read(createRef, in: db, scope: scope), let creationCommit = create.commit,
              create.baseline == nil, create.output == .init(tag: candidate), create.output.tag == link.output.tag,
              try TagCoding.encode(create.request) == TagCoding.encode(.init(reference: createRef, mutation: .create(candidate))) else {
            throw TaskPersistenceError.corruptRecord
        }
        return .init(creation: .init(request: createRef, commit: creationCommit, output: create.output), attachment: attachment)
    }

    private static func validateOrder(_ order: [CommitRequestRef], in db: Database) throws {
        var previous: Int64?
        for ref in order {
            guard let rowID = try Int64.fetchOne(db, sql: "SELECT rowid FROM requests WHERE library=? AND invocation=? AND request=?",
                arguments: BookmarkOfflineRows.key(ref)),
                previous.map({ $0 < Int64.max && rowID == $0 + 1 }) ?? true else { throw TaskPersistenceError.corruptRecord }
            previous = rowID
        }
    }
}

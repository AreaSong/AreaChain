import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum TaskRecurrenceRows {
    static let tables: Set<String> = ["task_recurrence_rules", "task_recurrence_changes", "task_recurrence_applications"]
    static let schema = ["""
        CREATE TABLE task_recurrence_rules (
            library TEXT NOT NULL, task TEXT NOT NULL, revision TEXT NOT NULL, track TEXT NOT NULL,
            ordinal INTEGER NOT NULL CHECK(typeof(ordinal)='integer' AND ordinal >= 0),
            invocation TEXT NOT NULL, request TEXT NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, task, ordinal), UNIQUE(library, task, revision), UNIQUE(library, invocation, request),
            FOREIGN KEY(library, task) REFERENCES tasks(library, object),
            FOREIGN KEY(library, invocation, request) REFERENCES requests(library, invocation, request))
        """, """
        CREATE TABLE task_recurrence_changes (
            library TEXT NOT NULL, task TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(typeof(ordinal)='integer' AND ordinal > 0),
            invocation TEXT NOT NULL, request TEXT NOT NULL, PRIMARY KEY(library, task, ordinal), UNIQUE(library, invocation, request),
            FOREIGN KEY(library, task) REFERENCES tasks(library, object),
            FOREIGN KEY(library, invocation, request) REFERENCES requests(library, invocation, request))
        """, """
        CREATE TABLE task_recurrence_applications (
            library TEXT NOT NULL, task TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(typeof(ordinal)='integer' AND ordinal >= 0),
            rule_revision TEXT NOT NULL, first BLOB, end_exclusive BLOB, PRIMARY KEY(library, task, ordinal),
            FOREIGN KEY(library, task, rule_revision) REFERENCES task_recurrence_rules(library, task, revision))
        """]

    static func request(_ ref: CommitRequestRef, kind: LocalRequestKind = .taskRecurrence, in db: Database) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=? AND kind=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString, kind.rawValue])
    }

    static func insertCreation(_ value: TaskRecurrenceCreation, payload: Data, commit: CommitID, in db: Database) throws {
        let ref = value.reference, object = value.input.definition.reference.object, rule = value.input.rule
        let library = ref.library.rawValue.uuidString, invocation = ref.invocation.rawValue.uuidString, request = ref.request.rawValue.uuidString
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,output,commit_id) VALUES (?,?,?,'taskRecurrence',?,?,?)
            """, arguments: [library, invocation, request, payload, payload, commit.rawValue.uuidString])
        try insertRule(rule, task: object, ordinal: 0, request: ref, in: db)
        try writeApplication(.init(ordinal: 0, rule: rule, first: nil, end: nil), task: object, in: db)
    }

    static func creation(_ row: Row, in db: Database, scope: LibraryScope) throws -> CommitReceipt<TaskRecurrenceDefinition> {
        let raw: Data = row["input"]
        let request = try TaskRecurrenceCoding.creation(from: raw), ref = request.reference, input = request.input
        guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
              row["kind"] as String == "taskRecurrence", row["output"] as Data == raw, row["baseline"] as Data? == nil,
              row["capture_parent"] as String? == nil, let commitText: String = row["commit_id"] else {
            throw TaskPersistenceError.corruptRecord
        }
        let object = input.definition.reference.object
        guard let ruleRow = try Row.fetchOne(db, sql: """
            SELECT * FROM task_recurrence_rules WHERE library=? AND task=? AND ordinal=0
            """, arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]),
              ruleRow["invocation"] as String == ref.invocation.rawValue.uuidString,
              ruleRow["request"] as String == ref.request.rawValue.uuidString, try rule(ruleRow) == input.rule else {
            throw TaskPersistenceError.corruptRecord
        }
        try ContentRevisionHistory.require(.definition, metadata: input.definition.reference, document: input.document, in: db)
        try validateCurrentCreationFields(input, in: db)
        return try .init(request: ref, commit: .init(rawValue: ParentTopologyHistory.canonicalUUID(commitText)), output: input)
    }

    static func currentRule(_ task: ObjectRef, in db: Database) throws -> TaskRecurrenceRule? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT * FROM task_recurrence_rules WHERE library=? AND task=? ORDER BY ordinal DESC LIMIT 1
            """, arguments: [task.library.rawValue.uuidString, task.object.rawValue.uuidString]) else { return nil }
        return try rule(row)
    }

    static func rule(_ row: Row) throws -> TaskRecurrenceRule {
        let value = try TaskRecurrenceCoding.rule(from: row["payload"])
        guard row["revision"] as String == value.revision.rawValue.uuidString, row["track"] as String == value.track.rawValue.uuidString else {
            throw TaskPersistenceError.corruptRecord
        }
        return value
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let unbacked = try Row.fetchCursor(db, sql: """
            SELECT t.library, t.object, t.revision, t.payload FROM tasks t WHERE NOT EXISTS (
                SELECT 1 FROM task_recurrence_rules r WHERE r.library=t.library AND r.task=t.object)
            AND NOT EXISTS (SELECT 1 FROM occurrences o WHERE o.library=t.library AND o.task=t.object)
            """)
        while let row = try unbacked.next() {
            try cancellation?.check()
            let ref = ObjectRef(library: .init(rawValue: try ParentTopologyHistory.canonicalUUID(row["library"])),
                                object: .init(rawValue: try ParentTopologyHistory.canonicalUUID(row["object"])))
            guard try TaskStoreRowValidation.definition(row, reference: ref).kind == .oneTime else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        guard try Row.fetchOne(db, sql: """
            SELECT 1 FROM task_recurrence_rules r WHERE NOT EXISTS (
                SELECT 1 FROM task_recurrence_rules f WHERE f.library=r.library AND f.task=r.task AND f.ordinal=0)
            UNION ALL SELECT 1 FROM task_recurrence_changes c WHERE NOT EXISTS (
                SELECT 1 FROM task_recurrence_rules f WHERE f.library=c.library AND f.task=c.task AND f.ordinal=0)
            UNION ALL SELECT 1 FROM requests q WHERE q.kind='taskRecurrenceChange' AND NOT EXISTS (
                SELECT 1 FROM task_recurrence_changes c WHERE c.library=q.library AND c.invocation=q.invocation AND c.request=q.request)
            LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM task_recurrence_rules WHERE ordinal=0 ORDER BY task")
        while let row = try rows.next() {
            try cancellation?.check()
            let ref = try CommitRequestRef(library: .init(validating: row["library"]),
                invocation: .init(validating: row["invocation"]), request: .init(validating: row["request"]))
            guard let source = try request(ref, in: db) else { throw TaskPersistenceError.corruptRecord }
            let receipt = try creation(source, in: db, scope: scope)
            guard receipt.output.definition.reference.object.object.rawValue.uuidString == row["task"] as String else {
                throw TaskPersistenceError.corruptRecord
            }
            try TaskRecurrenceChangeAudit.validate(receipt, in: db, scope: scope, cancellation: cancellation)
        }
    }

    static func validateOccurrence(_ occurrence: TaskOccurrence, configured: Bool, in db: Database) throws {
        guard configured == (occurrence.recurrence != nil) else { throw TaskPersistenceError.corruptRecord }
        guard let recurrence = occurrence.recurrence else { return }
        let origin = recurrence.origin
        let reference = occurrence.reference, task = reference.task
        guard reference == RecurrenceOccurrenceIdentity.reference(task: task, key: origin.key),
              let application = try application(recurrence.application, task: task, in: db),
              application.rule.revision == origin.ruleRevision, application.rule.track == origin.key.track else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    private static func validateCurrentCreationFields(_ input: TaskRecurrenceDefinition, in db: Database) throws {
        let ref = input.definition.reference.object
        let keys: StatementArguments = [ref.library.rawValue.uuidString, ref.object.rawValue.uuidString]
        guard let task = try Row.fetchOne(db, sql: "SELECT revision,payload FROM tasks WHERE library=? AND object=?", arguments: keys),
              let body = try Row.fetchOne(db, sql: "SELECT revision,payload FROM documents WHERE library=? AND object=?", arguments: keys) else {
            throw TaskPersistenceError.corruptRecord
        }
        let definition = try TaskStoreRowValidation.definition(task, reference: ref)
        let document = try TaskSnapshotCoding.document(from: body["payload"])
        guard definition.kind == .repeating, document.owner == input.document.owner,
              document.revision.rawValue.uuidString == body["revision"] as String else { throw TaskPersistenceError.corruptRecord }
        if definition.reference == input.definition.reference {
            guard definition == input.definition, definition.title.utf8.elementsEqual(input.definition.title.utf8) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        if document.revision == input.document.revision, document != input.document { throw TaskPersistenceError.corruptRecord }
    }
}

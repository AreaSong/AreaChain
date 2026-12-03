import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum TaskStoreSchema {
    static let format = 44
    static let statements = [
        """
        CREATE TABLE store_scope (library TEXT PRIMARY KEY NOT NULL, format INTEGER NOT NULL CHECK(format = \(format)),
            business_head INTEGER NOT NULL DEFAULT 0 CHECK(typeof(business_head) = 'integer' AND business_head >= 0),
            pipeline_head INTEGER NOT NULL DEFAULT 0 CHECK(typeof(pipeline_head) = 'integer' AND pipeline_head >= 0),
            capture_head INTEGER NOT NULL DEFAULT 0 CHECK(typeof(capture_head) = 'integer' AND capture_head >= 0))
        """,
        """
        CREATE TABLE objects (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task', 'record', 'resource', 'collection', 'bookmark', 'tag')),
            PRIMARY KEY(library, object), UNIQUE(library, object, kind), FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE task_parent_state (
            library TEXT PRIMARY KEY NOT NULL, initial_revision TEXT NOT NULL, revision TEXT NOT NULL,
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE task_parent_links (
            library TEXT NOT NULL, child TEXT NOT NULL, parent TEXT NOT NULL, CHECK(child <> parent),
            PRIMARY KEY(library, child), UNIQUE(library, parent, child),
            FOREIGN KEY(library, child) REFERENCES tasks(library, object),
            FOREIGN KEY(library, parent) REFERENCES tasks(library, object))
        """,
        """
        CREATE TABLE tasks (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, payload BLOB NOT NULL,
            recycled INTEGER NOT NULL DEFAULT 0 CHECK(typeof(recycled)='integer' AND recycled IN (0,1)),
            kind TEXT NOT NULL DEFAULT 'task' CHECK(kind = 'task'), PRIMARY KEY(library, object),
            FOREIGN KEY(library, object, kind) REFERENCES objects(library, object, kind))
        """,
        """
        CREATE TABLE occurrences (
            library TEXT NOT NULL, task TEXT NOT NULL, occurrence TEXT NOT NULL,
            revision TEXT NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, task, occurrence), FOREIGN KEY(library, task) REFERENCES tasks(library, object))
        """,
        """
        CREATE TABLE occurrence_revisions (
            library TEXT NOT NULL, task TEXT NOT NULL, occurrence TEXT NOT NULL, revision TEXT NOT NULL,
            PRIMARY KEY(library, task, occurrence, revision),
            FOREIGN KEY(library, task, occurrence) REFERENCES occurrences(library, task, occurrence))
        """,
        """
        CREATE TABLE records (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, created_at REAL NOT NULL, payload BLOB NOT NULL,
            recycled INTEGER NOT NULL DEFAULT 0 CHECK(typeof(recycled)='integer' AND recycled IN (0,1)),
            kind TEXT NOT NULL DEFAULT 'record' CHECK(kind = 'record'), PRIMARY KEY(library, object),
            FOREIGN KEY(library, object, kind) REFERENCES objects(library, object, kind))
        """,
        """
        CREATE TABLE documents (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL, object_kind TEXT NOT NULL, task TEXT, record TEXT,
            revision TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(library, object),
            CHECK((kind = 'record' AND object_kind = 'record' AND task IS NULL AND record IS NOT NULL AND record = object) OR
                  (kind = 'taskDescription' AND object_kind = 'task' AND task IS NOT NULL AND task = object AND record IS NULL)),
            FOREIGN KEY(library, object, object_kind) REFERENCES objects(library, object, kind),
            FOREIGN KEY(library, task) REFERENCES tasks(library, object),
            FOREIGN KEY(library, record) REFERENCES records(library, object))
        """,
        """
        CREATE TABLE resources (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, current_revision TEXT NOT NULL,
            created_at REAL NOT NULL, payload BLOB NOT NULL,
            recycled INTEGER NOT NULL DEFAULT 0 CHECK(typeof(recycled)='integer' AND recycled IN (0,1)),
            kind TEXT NOT NULL DEFAULT 'resource' CHECK(kind = 'resource'),
            PRIMARY KEY(library, object), FOREIGN KEY(library, object, kind) REFERENCES objects(library, object, kind),
            FOREIGN KEY(library, object, current_revision) REFERENCES resource_versions(library, object, revision) DEFERRABLE INITIALLY DEFERRED)
        """,
        """
        CREATE TABLE resource_versions (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, digest TEXT NOT NULL, byte_count INTEGER NOT NULL,
            payload BLOB NOT NULL, PRIMARY KEY(library, object, revision),
            FOREIGN KEY(library, object) REFERENCES resources(library, object))
        """,
        """
        CREATE TABLE requests (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL,
            kind TEXT NOT NULL CHECK(kind IN ('task','record','resource','ocr','collection','taskParent','bookmark','collectionParent','tag'
                ,'taskRecurrence','taskRecurrenceChange','taskDefinitionEdit','ocrTaskDescription','taskLifecycle','taskGroup','taskGroupHistory',
                'taskParentHistory')),
            input BLOB NOT NULL, baseline BLOB, output BLOB NOT NULL, commit_id TEXT, capture_parent TEXT,
            observed_business_head INTEGER CHECK(
                CASE WHEN kind='taskGroup' OR (kind='taskParent' AND commit_id IS NULL)
                    THEN typeof(observed_business_head)='integer' AND observed_business_head>=0
                    ELSE observed_business_head IS NULL END),
            PRIMARY KEY(library, invocation, request), FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE ocr_jobs (
            library TEXT NOT NULL, invocation TEXT NOT NULL, revision TEXT NOT NULL,
            request_invocation TEXT NOT NULL, request_id TEXT NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, invocation), FOREIGN KEY(library) REFERENCES store_scope(library),
            FOREIGN KEY(library, request_invocation, request_id) REFERENCES requests(library, invocation, request) DEFERRABLE INITIALLY DEFERRED)
        """,
        """
        CREATE TABLE resource_outputs (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL,
            purpose TEXT NOT NULL CHECK(purpose IN ('capture','imageEdit','clipboard','fileImport')), object TEXT NOT NULL, version TEXT NOT NULL,
            observation TEXT, source_object TEXT, source_version TEXT, input BLOB NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, invocation, request), UNIQUE(library, object, version),
            CHECK((purpose='fileImport' AND observation IS NULL AND source_object IS NULL AND source_version IS NULL) OR
                (purpose='capture' AND observation IS NULL AND source_object IS NULL AND source_version IS NULL) OR
                (purpose='clipboard' AND observation IS NOT NULL AND source_object IS NULL AND source_version IS NULL) OR
                (purpose='imageEdit' AND observation IS NULL AND source_object IS NOT NULL AND source_version IS NOT NULL)),
            FOREIGN KEY(library) REFERENCES store_scope(library),
            FOREIGN KEY(library,source_object,source_version) REFERENCES resource_versions(library,object,revision))
        """,
        """
        CREATE TABLE clipboard_records (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, observation TEXT NOT NULL,
            object TEXT NOT NULL, input BLOB NOT NULL, PRIMARY KEY(library,invocation,request), UNIQUE(library,object),
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE clipboard_conversions (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, observation TEXT NOT NULL,
            object TEXT NOT NULL, source_object TEXT NOT NULL, source_version TEXT NOT NULL, input BLOB NOT NULL, accepted BLOB,
            PRIMARY KEY(library,invocation,request), UNIQUE(library,object),
            FOREIGN KEY(library) REFERENCES store_scope(library),
            FOREIGN KEY(library,source_object,source_version) REFERENCES resource_versions(library,object,revision))
        """,
        """
        CREATE TABLE file_import_batches (
            library TEXT NOT NULL, batch TEXT NOT NULL, input BLOB NOT NULL,
            collection_invocation TEXT, collection_request TEXT, collection_object TEXT,
            CHECK((collection_invocation IS NULL AND collection_request IS NULL AND collection_object IS NULL) OR
                (collection_invocation IS NOT NULL AND collection_request IS NOT NULL AND collection_object IS NOT NULL)),
            PRIMARY KEY(library,batch), UNIQUE(library,collection_invocation,collection_request), UNIQUE(library,collection_object),
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE file_import_members (
            library TEXT NOT NULL, batch TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal>=0), entry TEXT NOT NULL,
            invocation TEXT NOT NULL, request TEXT NOT NULL, object TEXT NOT NULL, version TEXT NOT NULL,
            PRIMARY KEY(library,batch,entry), UNIQUE(library,batch,ordinal), UNIQUE(library,invocation,request), UNIQUE(library,object),
            FOREIGN KEY(library,batch) REFERENCES file_import_batches(library,batch))
        """,
        """
        CREATE TABLE image_drafts (
            library TEXT NOT NULL, draft TEXT NOT NULL, revision TEXT NOT NULL, deleted INTEGER NOT NULL CHECK(deleted IN (0,1)),
            source_object TEXT, source_version TEXT, payload BLOB, PRIMARY KEY(library,draft),
            CHECK((deleted=1 AND source_object IS NULL AND source_version IS NULL AND payload IS NULL) OR
                (deleted=0 AND source_object IS NOT NULL AND source_version IS NOT NULL AND payload IS NOT NULL)),
            FOREIGN KEY(library) REFERENCES store_scope(library),
            FOREIGN KEY(library,source_object,source_version) REFERENCES resource_versions(library,object,revision))
        """,
        """
        CREATE TABLE collections (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, deleted INTEGER NOT NULL CHECK(deleted IN (0,1)),
            payload BLOB NOT NULL, kind TEXT NOT NULL DEFAULT 'collection' CHECK(kind = 'collection'), PRIMARY KEY(library,object),
            FOREIGN KEY(library,object,kind) REFERENCES objects(library,object,kind))
        """,
        """
        CREATE TABLE collection_members (
            library TEXT NOT NULL, collection TEXT NOT NULL, member TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal >= 0),
            target_kind TEXT NOT NULL CHECK(target_kind IN ('task','record','resource','bookmark')), target_object TEXT NOT NULL, target_version TEXT,
            PRIMARY KEY(library,collection,member), UNIQUE(library,collection,ordinal),
            CHECK(target_kind = 'resource' OR target_version IS NULL),
            FOREIGN KEY(library,collection) REFERENCES collections(library,object),
            FOREIGN KEY(library,target_object,target_kind) REFERENCES objects(library,object,kind),
            FOREIGN KEY(library,target_object,target_version) REFERENCES resource_versions(library,object,revision))
        """,
        """
        CREATE TABLE bookmarks (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, recycled INTEGER NOT NULL CHECK(recycled IN (0,1)),
            payload BLOB NOT NULL, kind TEXT NOT NULL DEFAULT 'bookmark' CHECK(kind = 'bookmark'), PRIMARY KEY(library,object),
            FOREIGN KEY(library,object,kind) REFERENCES objects(library,object,kind))
        """
    ] + BookmarkOfflineRows.schema + CollectionParentRows.schema +
        [BusinessEffectLedger.schema, ContentRevisionHistory.schema] +
        PipelineRunRecord.schema + TagRows.schema + TaskCaptureRows.schema + TaskRecurrenceRows.schema +
        [OCRTaskDescriptionClaim.schema, TaskGroupHistoryMembers.schema]

    static let indexes = ["task_lifecycle_boundaries": BusinessEffectLedger.taskLifecycleIndex,
        LifecycleEffect.indexName: LifecycleEffect.indexSQL, TaskGroupHistoryMembers.indexName: TaskGroupHistoryMembers.indexSQL]

    static func prepare(_ db: Database, scope: LibraryScope) throws {
        let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        if tables.isEmpty {
            guard try Int.fetchOne(db, sql: "PRAGMA user_version") == 0 else { throw TaskPersistenceError.unsupportedStore }
            for statement in statements { try db.execute(sql: statement) }
            for statement in indexes.values { try db.execute(sql: statement) }
            try db.execute(sql: "PRAGMA user_version = \(format)")
            try db.execute(sql: "INSERT INTO store_scope(library, format) VALUES (?, ?)", arguments: [scope.library.rawValue.uuidString, format])
            let revision = UUID().uuidString
            try db.execute(sql: "INSERT INTO task_parent_state(library,initial_revision,revision) VALUES (?,?,?)",
                arguments: [scope.library.rawValue.uuidString, revision, revision])
            let collectionRevision = ObjectRevision.fresh().rawValue.uuidString
            try db.execute(sql: "INSERT INTO collection_parent_state(library,initial_revision,revision) VALUES (?,?,?)",
                arguments: [scope.library.rawValue.uuidString, collectionRevision, collectionRevision])
        }
        try validateAdmission(db, scope: scope)
    }

    static func validateAdmission(_ db: Database, scope: LibraryScope) throws {
        try validateExisting(db, scope: scope)
        try ContentRevisionHistory.validateStoredDocuments(db, scope: scope)
    }

    static func validateExisting(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws {
        try withValidatedHistory(db, scope: scope, cancellation: cancellation) { _ in }
    }

    static func withValidatedHistory<Value>(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil,
                                           _ use: (BusinessHistoryProjection) throws -> Value) throws -> Value {
        try validateIdentity(db, scope: scope)
        try cancellation?.check()
        let projection = try validateRelations(db, scope: scope, cancellation: cancellation)
        try cancellation?.check()
        return try use(projection)
    }

    static let tableNames = Set(["store_scope", "objects", "tasks", "occurrences", "records", "documents", "requests",
                                         "resources", "resource_versions", "ocr_jobs", "resource_outputs", "image_drafts", "clipboard_records",
                                         "clipboard_conversions", "file_import_batches", "file_import_members", "collections", "collection_members",
                                         "occurrence_revisions", "task_parent_state", "task_parent_links", "bookmarks"])
        .union(BookmarkOfflineRows.tables)
        .union(CollectionParentRows.tables)
        .union(TaskCaptureRows.tables)
        .union(TaskRecurrenceRows.tables)
        .union([OCRTaskDescriptionClaim.table, TaskGroupHistoryMembers.table])
        .union(["business_effects", "issued_content_revisions", "pipeline_runs", "pipeline_run_steps", "tags", "tag_memberships"])

    static func validateIdentity(_ db: Database, scope: LibraryScope) throws {
        let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        guard Set(tables) == tableNames,
              try Int.fetchOne(db, sql: "PRAGMA user_version") == format,
              try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM store_scope") == 1,
              try Int.fetchOne(db, sql: "SELECT format FROM store_scope") == format else { throw TaskPersistenceError.unsupportedStore }
        guard try String.fetchOne(db, sql: "SELECT library FROM store_scope") == scope.library.rawValue.uuidString else {
            throw TaskPersistenceError.wrongLibrary
        }
        let sql = try String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        let normalize: (String) -> String = { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        guard Set(sql.map(normalize)) == Set(statements.map(normalize)) else {
            throw TaskPersistenceError.unsupportedStore
        }
        for (name, expected) in indexes {
            let actual = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE type='index' AND name=?", arguments: [name])
            guard actual.map(normalize) == normalize(expected) else { throw TaskPersistenceError.unsupportedStore }
        }
    }

    static func validateScope(_ db: Database, scope: LibraryScope) throws {
        do {
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM store_scope") == 1,
                  try String.fetchOne(db, sql: "SELECT library FROM store_scope") == scope.library.rawValue.uuidString,
                  try Int.fetchOne(db, sql: "SELECT format FROM store_scope") == format else { throw TaskPersistenceError.corruptRecord }
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    /// 此候选按事务核对存量外键；开启 foreign_keys 不能证明其它连接没有写入过孤儿。
    @discardableResult
    static func validateRelations(_ db: Database, scope: LibraryScope,
                                  cancellation: ContentSearchCancellation? = nil) throws -> BusinessHistoryProjection {
        try validateScope(db, scope: scope)
        do {
            try cancellation?.check()
            try validateRootKeys(db, scope: scope, cancellation: cancellation)
            guard try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else { throw TaskPersistenceError.corruptRecord }
            try OccurrenceRevisionHistory.validate(db, scope: scope, cancellation: cancellation)
            try ContentRevisionHistory.validate(db, scope: scope, cancellation: cancellation)
            guard try Row.fetchOne(db, sql: """
                SELECT 1 FROM objects o WHERE
                    (o.kind = 'task' AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.library=o.library AND t.object=o.object)) OR
                    (o.kind = 'record' AND (NOT EXISTS (SELECT 1 FROM records r WHERE r.library=o.library AND r.object=o.object) OR
                        NOT EXISTS (SELECT 1 FROM documents d WHERE d.library=o.library AND d.object=o.object AND d.kind='record'))) OR
                    (o.kind = 'resource' AND NOT EXISTS (SELECT 1 FROM resources r WHERE r.library=o.library AND r.object=o.object)) OR
                    (o.kind = 'collection' AND NOT EXISTS (SELECT 1 FROM collections c WHERE c.library=o.library AND c.object=o.object)) OR
                    (o.kind = 'bookmark' AND NOT EXISTS (SELECT 1 FROM bookmarks b WHERE b.library=o.library AND b.object=o.object)) OR
                    (o.kind = 'tag' AND NOT EXISTS (SELECT 1 FROM tags t WHERE t.library=o.library AND t.object=o.object))
                LIMIT 1
                """) == nil else { throw TaskPersistenceError.corruptRecord }
            try validateDocuments(db, cancellation: cancellation)
            try RecordStoreValidation.validate(db, scope: scope, cancellation: cancellation)
            try ResourceStoreValidation.validate(db, scope: scope, cancellation: cancellation)
            try OCRStoreValidation.validate(db, scope: scope, cancellation: cancellation)
            try ResourceOutputJournalValidation.validate(db, scope: scope, cancellation: cancellation)
            try ClipboardRecordJournal.validateAll(db, scope: scope, cancellation: cancellation)
            try FileImportBatchJournal.validateAll(db, scope: scope, cancellation: cancellation)
            try ClipboardRichJournal.validateAll(db, scope: scope, cancellation: cancellation)
            try ImageEditDraftRecord.validateAll(db, scope: scope, cancellation: cancellation)
            try CollectionStoreValidation.validateAll(db, scope: scope)
            let projection = try BusinessEffectLedger.validateRequestsAndEffects(db, scope: scope, cancellation: cancellation)
            try PipelineRunRecord.validate(db, scope: scope, cancellation: cancellation)
            return projection
        } catch ContentSearchError.cancelled { throw ContentSearchError.cancelled }
        catch ResourceValidation.unsupportedProtection { throw ResourceValidation.unsupportedProtection }
        catch RecordValidation.unsupportedProtection { throw RecordValidation.unsupportedProtection }
        catch { throw TaskPersistenceError.corruptRecord }
    }

    static func validateRootKeys(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws {
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT library, object FROM objects UNION ALL SELECT library, object FROM tasks
            UNION ALL SELECT library, object FROM documents UNION ALL SELECT library, object FROM records
            UNION ALL SELECT library, object FROM resources UNION ALL SELECT library, object FROM resource_versions
            UNION ALL SELECT library, object FROM collections
            UNION ALL SELECT library, object FROM bookmarks
            """)
        while let row = try cursor.next() {
            try cancellation?.check()
            let object: String = row["object"]
            guard row["library"] as String == scope.library.rawValue.uuidString,
                  UUID(uuidString: object)?.uuidString == object else { throw TaskPersistenceError.corruptRecord }
        }
    }

    static func validateDocuments(_ db: Database, cancellation: ContentSearchCancellation? = nil) throws {
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT d.library, d.object, d.kind, d.revision, d.payload,
                   t.library AS parent_library, t.object AS parent_object,
                   t.revision AS parent_revision, t.payload AS parent_payload
            FROM documents d LEFT JOIN tasks t
                ON d.kind='taskDescription' AND t.library=d.library AND t.object=d.object
            """)
        var owners: Set<ObjectRef> = []
        while let row = try cursor.next() {
            try cancellation?.check()
            let document = try TaskSnapshotCoding.document(from: row["payload"])
            guard document.owner.object.library.rawValue.uuidString == row["library"],
                  document.owner.object.object.rawValue.uuidString == row["object"],
                  document.revision.rawValue.uuidString == row["revision"],
                  document.owner.kind.rawValue == row["kind"] as String else {
                throw TaskPersistenceError.corruptRecord
            }
            // 缺父必须留下 LEFT JOIN 行接受拒绝；重复匹配也不能把一份正文静默放大或取首项。
            guard owners.insert(document.owner.object).inserted else { throw TaskPersistenceError.corruptRecord }
            if document.owner.kind == .taskDescription {
                guard let data: Data = row["parent_payload"], let revision: String = row["parent_revision"],
                      row["parent_library"] as String? == document.owner.object.library.rawValue.uuidString,
                      row["parent_object"] as String? == document.owner.object.object.rawValue.uuidString else {
                    throw TaskPersistenceError.corruptRecord
                }
                let definition = try TaskSnapshotCoding.definition(from: data)
                guard definition.reference.object == document.owner.object, definition.reference.revision.rawValue.uuidString == revision else {
                    throw TaskPersistenceError.corruptRecord
                }
            }
        }
    }
}

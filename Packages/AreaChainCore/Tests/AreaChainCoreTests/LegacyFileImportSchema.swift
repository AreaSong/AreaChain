/// 原a6cf9dd已提交schema11完整SQL；不从当前schema修改version伪造旧格式。
enum LegacyFileImportSchema {
    static let version11 = [
        "CREATE TABLE store_scope (library TEXT PRIMARY KEY NOT NULL, format INTEGER NOT NULL CHECK(format = 11))",
        """
        CREATE TABLE objects (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task', 'record', 'resource')),
            PRIMARY KEY(library, object), UNIQUE(library, object, kind), FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE tasks (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, payload BLOB NOT NULL,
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
        CREATE TABLE records (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, created_at REAL NOT NULL, payload BLOB NOT NULL,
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
            created_at REAL NOT NULL, payload BLOB NOT NULL, kind TEXT NOT NULL DEFAULT 'resource' CHECK(kind = 'resource'),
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
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task', 'record', 'resource', 'ocr')),
            input BLOB NOT NULL, baseline BLOB, output BLOB NOT NULL, commit_id TEXT,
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
            purpose TEXT NOT NULL CHECK(purpose IN ('capture','imageEdit','clipboard')), object TEXT NOT NULL, version TEXT NOT NULL,
            observation TEXT, source_object TEXT, source_version TEXT, input BLOB NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, invocation, request), UNIQUE(library, object, version),
            CHECK((purpose='capture' AND observation IS NULL AND source_object IS NULL AND source_version IS NULL) OR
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
        CREATE TABLE image_drafts (
            library TEXT NOT NULL, draft TEXT NOT NULL, revision TEXT NOT NULL, deleted INTEGER NOT NULL CHECK(deleted IN (0,1)),
            source_object TEXT, source_version TEXT, payload BLOB, PRIMARY KEY(library,draft),
            CHECK((deleted=1 AND source_object IS NULL AND source_version IS NULL AND payload IS NULL) OR
                (deleted=0 AND source_object IS NOT NULL AND source_version IS NOT NULL AND payload IS NOT NULL)),
            FOREIGN KEY(library) REFERENCES store_scope(library),
            FOREIGN KEY(library,source_object,source_version) REFERENCES resource_versions(library,object,revision))
        """

    ]
}

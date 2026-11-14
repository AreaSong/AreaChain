import Foundation

/// 已发布到本地开发历史的真实schema3；不随当前schema提升而重造旧格式。
enum LegacyRecordSchema {
    static let version3 = [
        "CREATE TABLE store_scope (library TEXT PRIMARY KEY NOT NULL, format INTEGER NOT NULL CHECK(format = 3))",
        """
        CREATE TABLE objects (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task', 'record')),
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
        CREATE TABLE documents (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL, object_kind TEXT NOT NULL, task TEXT,
            revision TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(library, object),
            CHECK((kind = 'record' AND object_kind = 'record' AND task IS NULL) OR
                  (kind = 'taskDescription' AND object_kind = 'task' AND task IS NOT NULL AND task = object)),
            FOREIGN KEY(library, object, object_kind) REFERENCES objects(library, object, kind),
            FOREIGN KEY(library, task) REFERENCES tasks(library, object))
        """,
        """
        CREATE TABLE task_requests (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL,
            input BLOB NOT NULL, baseline BLOB, output BLOB NOT NULL, commit_id TEXT,
            PRIMARY KEY(library, invocation, request), FOREIGN KEY(library) REFERENCES store_scope(library))
        """
    ]
}

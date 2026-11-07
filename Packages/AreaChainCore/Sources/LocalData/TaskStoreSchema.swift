import ApplicationCore
import CoreContracts
import GRDB

enum TaskStoreSchema {
    static let statements = [
        "CREATE TABLE store_scope (library TEXT PRIMARY KEY NOT NULL, format INTEGER NOT NULL CHECK(format = 1))",
        """
        CREATE TABLE tasks (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, object), FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE occurrences (
            library TEXT NOT NULL, task TEXT NOT NULL, occurrence TEXT NOT NULL,
            revision TEXT NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library, task, occurrence), FOREIGN KEY(library, task) REFERENCES tasks(library, object))
        """
    ]

    static func prepare(_ db: Database, scope: LibraryScope) throws {
        let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        if tables.isEmpty {
            guard try Int.fetchOne(db, sql: "PRAGMA user_version") == 0 else { throw TaskPersistenceError.unsupportedStore }
            for statement in statements { try db.execute(sql: statement) }
            try db.execute(sql: "PRAGMA user_version = 1")
            try db.execute(sql: "INSERT INTO store_scope(library, format) VALUES (?, 1)", arguments: [scope.library.rawValue.uuidString])
        }
        try validateExisting(db, scope: scope)
    }

    static func validateExisting(_ db: Database, scope: LibraryScope) throws {
        let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        guard Set(tables) == Set(["store_scope", "tasks", "occurrences"]),
              try Int.fetchOne(db, sql: "PRAGMA user_version") == 1,
              try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM store_scope") == 1,
              try Int.fetchOne(db, sql: "SELECT format FROM store_scope") == 1 else { throw TaskPersistenceError.unsupportedStore }
        guard try String.fetchOne(db, sql: "SELECT library FROM store_scope") == scope.library.rawValue.uuidString else {
            throw TaskPersistenceError.wrongLibrary
        }
        let sql = try String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        let normalize: (String) -> String = { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        guard Set(sql.map(normalize)) == Set(statements.map(normalize)) else {
            throw TaskPersistenceError.unsupportedStore
        }
        try validateRelations(db, scope: scope)
    }

    static func validateScope(_ db: Database, scope: LibraryScope) throws {
        do {
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM store_scope") == 1,
                  try String.fetchOne(db, sql: "SELECT library FROM store_scope") == scope.library.rawValue.uuidString,
                  try Int.fetchOne(db, sql: "SELECT format FROM store_scope") == 1 else { throw TaskPersistenceError.corruptRecord }
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    /// 此候选按事务核对存量外键；开启 foreign_keys 不能证明其它连接没有写入过孤儿。
    static func validateRelations(_ db: Database, scope: LibraryScope) throws {
        try validateScope(db, scope: scope)
        do {
            guard try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else { throw TaskPersistenceError.corruptRecord }
        } catch { throw TaskPersistenceError.corruptRecord }
    }
}

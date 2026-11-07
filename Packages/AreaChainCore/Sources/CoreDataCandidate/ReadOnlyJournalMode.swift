import ApplicationCore
import Foundation
import SQLite3

/// 仅观察文件的持久 journal 配置；不是 Core Data 写连接或其内部 SQLite 版本的证据。
enum ReadOnlyJournalMode {
    static func read(_ url: URL) throws -> String {
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard opened == SQLITE_OK, let database = handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw TaskPersistenceError.unsupportedStore
        }
        defer { sqlite3_close_v2(database) }
        guard sqlite3_db_readonly(database, "main") == 1 else { throw TaskPersistenceError.unsupportedStore }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA journal_mode", -1, &statement, nil) == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            throw TaskPersistenceError.unsupportedStore
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
            throw TaskPersistenceError.unsupportedStore
        }
        let mode = String(cString: text)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw TaskPersistenceError.unsupportedStore }
        return mode
    }
}

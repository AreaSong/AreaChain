import ApplicationCore
import CoreContracts
import Foundation
import GRDB
import SQLite3

#if os(macOS)
enum OrdinaryStoreOpening {
    final class Admission {
        let files: OrdinaryStoreFiles
        let scope: LibraryScope
        private let preflight: DatabaseQueue

        init(files: OrdinaryStoreFiles, scope: LibraryScope) throws {
            try files.verify()
            let header = try ManagedStoreFiles.readPrefix(20, of: files.database, in: files.directory)
            guard header.count == 20, header[18] == 2, header[19] == 2 else { throw TaskPersistenceError.unsupportedStore }
            let readOnly = try OrdinaryStoreOpening.connection(files, readOnly: true)
            do {
                let hasWAL = try files.walHasFrames()
                try readOnly.read { db in
                    // 发布前已将库身份和格式落到主文件。非空 WAL 的逻辑内容由后续 writer 全量核对。
                    if hasWAL { try TaskStoreSchema.validateIdentity(db, scope: scope) }
                    else { try OrdinaryStoreOpening.validateContents(db, scope: scope) }
                }
                try files.verify()
            } catch {
                try? readOnly.close()
                throw error
            }
            self.files = files; self.scope = scope; preflight = readOnly
        }

        func close() throws { try preflight.close() }

        func openWriter(audit: WriteAuditState) throws -> DatabaseQueue {
            defer { try? preflight.close() }
            let writer = try OrdinaryStoreOpening.connection(files, readOnly: false)
            do {
                audit.didAdmissionAudits(1)
                try OrdinaryStoreOpening.configure(writer, files: files, scope: scope, audit: audit, seed: false)
                return writer
            } catch {
                try? writer.close()
                throw error
            }
        }
    }

    static func seed(_ files: OrdinaryStoreFiles, scope: LibraryScope) throws {
        // 原 URI 在只读连接核得真实路径后保持打开，之后不再回退用可能带 CREATE 的普通路径。
        let probe = try connection(files, readOnly: true)
        defer { try? probe.close() }
        try probe.read { db in
            if try seedIsEmpty(db) { return }
            try TaskStoreSchema.validateIdentity(db, scope: scope)
        }
        let writer = try connection(files, readOnly: false)
        defer { try? writer.close() }
        try configure(writer, files: files, scope: scope, audit: WriteAuditState(), seed: true)
        try writer.writeWithoutTransaction { db in
            try files.verify()
            let frames = try db.checkpoint(.truncate)
            guard frames.walFrameCount == 0, frames.checkpointedFrameCount == 0 else {
                throw OrdinaryLocalLibraryError.incompleteCreation
            }
        }
        try writer.close()
        guard try !files.walHasFrames() else { throw OrdinaryLocalLibraryError.incompleteCreation }
    }

    private static func connection(_ files: OrdinaryStoreFiles, readOnly: Bool) throws -> DatabaseQueue {
        try files.verify()
        var configuration = Configuration()
        configuration.readonly = readOnly
        configuration.journalMode = .default
        configuration.busyMode = .timeout(0.2)
        configuration.foreignKeysEnabled = true
        configuration.publicStatementArguments = false
        configuration.prepareDatabase { db in
            // GRDB 在首个实际格式读取前调用。只读 URI 也必须确认 SQLite 没按字面路径打开。
            try files.verify()
            if !readOnly {
                // SQLite 可以把 mode=rw 降为只读，且 WAL 下空的 IMMEDIATE 事务仍可能成功。
                guard let connection = db.sqliteConnection, sqlite3_db_readonly(connection, "main") == 0 else {
                    throw OrdinaryLocalLibraryError.unsupportedConnection
                }
            }
            let row = try Row.fetchOne(db, sql: "PRAGMA database_list")
            guard let name = row?["file"] as String?, name.hasPrefix("/"),
                  try ManagedStoreFiles.canonicalSystemPath(URL(fileURLWithPath: name)) == files.database.url.path else {
                throw OrdinaryLocalLibraryError.unsupportedConnection
            }
            try files.verify()
        }
        let mode = readOnly ? "ro&immutable=1" : "rw"
        return try DatabaseQueue(path: files.database.url.absoluteString + "?mode=" + mode, configuration: configuration)
    }

    private static func configure(_ writer: DatabaseQueue, files: OrdinaryStoreFiles, scope: LibraryScope,
                                  audit: WriteAuditState, seed: Bool) throws {
        try writer.writeWithoutTransaction { db in
            try files.verify()
            if seed { try prepareJournal(db, scope: scope) }
            guard try String.fetchOne(db, sql: "PRAGMA journal_mode") == "wal" else { throw TaskPersistenceError.unsupportedStore }
            try db.execute(sql: "PRAGMA synchronous = FULL")
            var stamp: WriteAuditStamp?
            do {
                try db.inTransaction(.immediate) {
                    try files.verify()
                    if seed { try TaskStoreSchema.prepare(db, scope: scope) }
                    else { try TaskStoreSchema.validateAdmission(db, scope: scope) }
                    try TaskStoreRowValidation.validateCurrent(db, scope: scope)
                    try files.verify()
                    audit.didInitialAudit()
                    stamp = try WriteAuditStamp.capture(db)
                    return .commit
                }
                audit.configure(stamp!)
                audit.committed(stamp)
            } catch {
                audit.invalidate()
                throw error
            }
        }
    }

    private static func prepareJournal(_ db: Database, scope: LibraryScope) throws {
        if try seedIsEmpty(db) {
            guard let journal = try String.fetchOne(db, sql: "PRAGMA journal_mode"),
                  ["delete", "wal"].contains(journal) else { throw TaskPersistenceError.unsupportedStore }
            if journal == "delete" {
                guard try String.fetchOne(db, sql: "PRAGMA journal_mode=WAL") == "wal" else { throw TaskPersistenceError.unsupportedStore }
            }
        } else {
            try validateContents(db, scope: scope)
        }
    }

    private static func seedIsEmpty(_ db: Database) throws -> Bool {
        guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master") == 0 else { return false }
        guard try Int.fetchOne(db, sql: "PRAGMA user_version") == 0 else { throw TaskPersistenceError.unsupportedStore }
        return true
    }

    private static func validateContents(_ db: Database, scope: LibraryScope) throws {
        try TaskStoreSchema.validateAdmission(db, scope: scope)
        try TaskStoreRowValidation.validateCurrent(db, scope: scope)
    }
}
#endif

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

enum TemporaryStoreOpening {
    static func open(url: URL, scope: LibraryScope, busyTimeout: TimeInterval, journal: TemporaryTaskStore.JournalMode,
                     audit: WriteAuditState, auditTrace: SQLAuditTrace?) throws -> DatabaseQueue {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.journalMode = journal == .wal ? .wal : .default
        configuration.busyMode = .timeout(busyTimeout)
        configuration.publicStatementArguments = false
        if let auditTrace {
            configuration.prepareDatabase { db in
                db.trace { if case .statement(let statement) = $0 { auditTrace.record(statement.sql, role: .writer) } }
            }
        }
        var admissionAudits = 0
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                var readOnly = Configuration()
                readOnly.readonly = true
                readOnly.publicStatementArguments = false
                if let auditTrace {
                    readOnly.prepareDatabase { db in
                        db.trace { if case .statement(let statement) = $0 { auditTrace.record(statement.sql, role: .readOnlyAdmission) } }
                    }
                }
                let probe = try DatabaseQueue(path: url.path, configuration: readOnly)
                defer { try? probe.close() }
                try probe.read { try TaskStoreSchema.validateAdmission($0, scope: scope) }
                admissionAudits += 1
                guard try probe.read({ try String.fetchOne($0, sql: "PRAGMA journal_mode") }) == journal.rawValue else {
                    throw TaskPersistenceError.unsupportedStore
                }
            }
            let ownedQueue = try DatabaseQueue(path: url.path, configuration: configuration)
            if journal == .rollbackDelete {
                try ownedQueue.writeWithoutTransaction {
                    guard try String.fetchOne($0, sql: "PRAGMA journal_mode=DELETE") == "delete" else { throw TaskPersistenceError.unsupportedStore }
                }
            }
            // GRDB 开启 WAL 时会先设置 NORMAL，必须在该初始化完成后恢复本候选声明的 FULL。
            try ownedQueue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA synchronous = FULL") }
            audit.didAdmissionAudits(admissionAudits)
            try ownedQueue.writeWithoutTransaction { db in
                var stamp: WriteAuditStamp?
                do {
                    try db.inTransaction(.immediate) {
                        try TaskStoreSchema.prepare(db, scope: scope)
                        audit.didInitialAudit()
                        stamp = try WriteAuditStamp.capture(db)
                        return .commit
                    }
                    // writer 自己完成验证；不能把只读准入连接的 data_version 转作资格。
                    audit.configure(stamp!)
                    audit.committed(stamp)
                } catch { audit.invalidate(); throw error }
            }
            return ownedQueue
        } catch { throw TemporaryTaskStore.mapped(error) }
    }

    static func location(root: URL, filename: String, scope: LibraryScope) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let actualRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let actualFile = actualRoot.appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        if root.isFileURL, !filename.isEmpty, ![".", ".."].contains(filename),
           !filename.contains("/"), actualRoot.pathComponents.count > temporary.pathComponents.count,
           actualRoot.pathComponents.starts(with: temporary.pathComponents), actualFile.deletingLastPathComponent() == actualRoot,
           FileManager.default.fileExists(atPath: actualRoot.path, isDirectory: &directory), directory.boolValue { return actualFile }
        do { return try InteractiveQASessionLocation.storeURL(root: root, filename: filename, library: scope.library) }
        catch { throw TaskPersistenceError.invalidLocation }
    }

}

extension TemporaryTaskStore {
    public convenience init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope,
                            busyTimeout: TimeInterval = 0.2, journal: JournalMode = .wal) throws {
        try self.init(temporaryRoot: temporaryRoot, filename: filename, scope: scope,
                      busyTimeout: busyTimeout, journal: journal, auditTrace: nil)
    }
}

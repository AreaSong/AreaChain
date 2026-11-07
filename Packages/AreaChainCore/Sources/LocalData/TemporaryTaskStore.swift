import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

/// 只接受已有的独立临时目录；不是生产路径、访问控制或通用数据库装配入口。
public final class TemporaryTaskStore: TaskPersistencePort, DocumentPersistencePort, Sendable {
    public enum JournalMode: String, Sendable { case wal = "wal", rollbackDelete = "delete" }
    let queue: DatabaseQueue
    let scope: LibraryScope

    public init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope,
                busyTimeout: TimeInterval = 0.2, journal: JournalMode = .wal) throws {
        let url = try Self.location(root: temporaryRoot, filename: filename)
        guard busyTimeout.isFinite, busyTimeout >= 0 else { throw TaskPersistenceError.invalidLocation }
        self.scope = scope
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.journalMode = journal == .wal ? .wal : .default
        configuration.busyMode = .timeout(busyTimeout)
        configuration.publicStatementArguments = false
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                var readOnly = Configuration()
                readOnly.readonly = true
                let probe = try DatabaseQueue(path: url.path, configuration: readOnly)
                defer { try? probe.close() }
                try probe.read { try TaskStoreSchema.validateExisting($0, scope: scope) }
                guard try probe.read({ try String.fetchOne($0, sql: "PRAGMA journal_mode") }) == journal.rawValue else {
                    throw TaskPersistenceError.unsupportedStore
                }
            }
            queue = try DatabaseQueue(path: url.path, configuration: configuration)
            if journal == .rollbackDelete {
                try queue.writeWithoutTransaction {
                    guard try String.fetchOne($0, sql: "PRAGMA journal_mode=DELETE") == "delete" else { throw TaskPersistenceError.unsupportedStore }
                }
            }
            // GRDB 开启 WAL 时会先设置 NORMAL，必须在该初始化完成后恢复本候选声明的 FULL。
            try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA synchronous = FULL") }
            try queue.write { try TaskStoreSchema.prepare($0, scope: scope) }
        } catch { throw Self.mapped(error) }
    }

    public func close() throws {
        do { try queue.close() } catch { throw Self.mapped(error) }
    }

    private static func location(root: URL, filename: String) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let actualRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let actualFile = actualRoot.appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        guard root.isFileURL, !filename.isEmpty, ![".", ".."].contains(filename),
              !filename.contains("/"), actualRoot.pathComponents.count > temporary.pathComponents.count,
              actualRoot.pathComponents.starts(with: temporary.pathComponents),
              actualFile.deletingLastPathComponent() == actualRoot,
              FileManager.default.fileExists(atPath: actualRoot.path, isDirectory: &directory), directory.boolValue else {
            throw TaskPersistenceError.invalidLocation
        }
        return actualFile
    }

    func validate(_ reference: ObjectRef) throws {
        guard scope.library == reference.library else { throw TaskPersistenceError.wrongLibrary }
    }

    static func mapped(_ error: Error) -> Error {
        if let error = error as? TaskPersistenceError { return error }
        if let error = error as? DomainValidation { return error }
        if error is DocumentValidation || error is DocumentPersistenceError { return error }
        if error is OccurrenceSnapshotValidation { return TaskPersistenceError.corruptRecord }
        if let error = error as? DatabaseError {
            if error.resultCode == .SQLITE_BUSY || error.resultCode == .SQLITE_LOCKED { return TaskPersistenceError.busy }
            if error.extendedResultCode == .SQLITE_CONSTRAINT_PRIMARYKEY || error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
                return TaskPersistenceError.duplicateIdentity
            }
            if error.resultCode == .SQLITE_CONSTRAINT { return TaskPersistenceError.invalidOccurrence }
        }
        return TaskPersistenceError.unavailable
    }
}

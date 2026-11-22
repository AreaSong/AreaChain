import ApplicationCore
import Foundation
import GRDB

/// 只描述同一个连接观察到的 SQLite 状态，不是授权或文件完整性凭证。
struct WriteAuditStamp: Equatable {
    let externalVersion: Int64
    let localChanges: Int64
    let configuration: [String]
    let schema: [String]
    let hasTriggers: Bool
    let hasOnlyStoreObjects: Bool

    static func validateNamespace(_ db: Database) throws {
        let databases = try Row.fetchAll(db, sql: "PRAGMA database_list")
        guard databases.allSatisfy({ ["main", "temp"].contains($0["name"] as String) }) else {
            throw TaskPersistenceError.unsupportedStore
        }
        let temporary = try Row.fetchAll(db, sql: "SELECT type FROM temp.sqlite_schema")
        guard temporary.allSatisfy({ $0["type"] as String == "trigger" }) else {
            // TEMP 同名表或视图可以遮蔽固定 SQL，完整审计也不能洗白该连接。
            throw TaskPersistenceError.unsupportedStore
        }
    }

    static func capture(_ db: Database) throws -> Self {
        try validateNamespace(db)
        let temporary = try Row.fetchAll(db, sql: "SELECT type FROM temp.sqlite_schema")
        let pragmas = ["user_version", "application_id", "schema_version", "foreign_keys", "ignore_check_constraints", "read_uncommitted",
                       "defer_foreign_keys", "query_only", "writable_schema", "recursive_triggers", "journal_mode", "synchronous"]
        let configuration = try pragmas.map { try String.fetchOne(db, sql: "PRAGMA \($0)") ?? "<missing>" }
        let rows = try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, coalesce(sql, '') AS sql FROM main.sqlite_schema ORDER BY type, name")
        let schema = rows.map { row in ["type", "name", "tbl_name", "sql"].map { row[$0] as String }.joined(separator: "\u{0}") }
        let changes = try changeCounters(db)
        return Self(externalVersion: changes.external, localChanges: changes.local, configuration: configuration,
                        schema: schema, hasTriggers: !temporary.isEmpty || rows.contains { $0["type"] as String == "trigger" },
                        hasOnlyStoreObjects: rows.allSatisfy { row in
                            let type: String = row["type"]
                            let name: String = row["name"]
                            return (type == "table" && ["store_scope", "objects", "tasks", "occurrences", "occurrence_revisions", "records", "documents",
                                "requests", "resources", "resource_versions", "ocr_jobs", "resource_outputs", "image_drafts",
                                "clipboard_records", "clipboard_conversions", "file_import_batches", "file_import_members",
                                "collections", "collection_members", "task_parent_state", "task_parent_links"].contains(name)) ||
                                (type == "index" && name.hasPrefix("sqlite_autoindex_") && row["sql"] as String == "")
                        })
    }

    static func changeCounters(_ db: Database) throws -> (external: Int64, local: Int64) {
        guard let external = try Int64.fetchOne(db, sql: "PRAGMA data_version"),
              let local = try Int64.fetchOne(db, sql: "SELECT total_changes()") else {
            throw TaskPersistenceError.unavailable
        }
        return (external, local)
    }
}

struct WriteAuditSnapshot: Equatable {
    let connectionExposed: Bool
    let hasCommittedRecord: Bool
    let admissionFullAudits: Int
    let initialFullAudits: Int
    let fullAudits: Int
    let controlledPostChecks: Int
}

/// 连接借出标记只允许单向变化；快照不提供句柄、回调或可执行访问入口。
final class WriteAuditState: @unchecked Sendable {
    private let lock = NSLock()
    private var exposed = false
    private var closed = false
    private var record: WriteAuditStamp?
    private var admissionFullAudits = 0
    private var initialFullAudits = 0
    private var fullAudits = 0
    private var controlledPostChecks = 0
    private var baseline: WriteAuditStamp?

    var snapshot: WriteAuditSnapshot {
        lock.lock(); defer { lock.unlock() }
        return .init(connectionExposed: exposed, hasCommittedRecord: record != nil,
                     admissionFullAudits: admissionFullAudits, initialFullAudits: initialFullAudits,
                     fullAudits: fullAudits, controlledPostChecks: controlledPostChecks)
    }

    func configure(_ stamp: WriteAuditStamp) {
        lock.lock(); defer { lock.unlock() }
        baseline = stamp
    }

    func matches(_ stamp: WriteAuditStamp) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return eligible(stamp) && record == stamp
    }

    func allowsControlledPost(_ stamp: WriteAuditStamp) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return eligible(stamp)
    }

    private func eligible(_ stamp: WriteAuditStamp) -> Bool {
        !exposed && !closed && !stamp.hasTriggers && stamp.hasOnlyStoreObjects &&
            stamp.configuration == baseline?.configuration && stamp.schema == baseline?.schema
    }

    func didControlledPostCheck() {
        lock.lock(); defer { lock.unlock() }
        controlledPostChecks += 1
    }

    func exposeConnection() {
        lock.lock(); defer { lock.unlock() }
        exposed = true
        record = nil
    }

    func didAdmissionAudits(_ count: Int) {
        lock.lock(); defer { lock.unlock() }
        admissionFullAudits += count
    }

    func didInitialAudit() {
        lock.lock(); defer { lock.unlock() }
        initialFullAudits += 1
    }

    func didFullAudit() {
        lock.lock(); defer { lock.unlock() }
        fullAudits += 1
    }

    func committed(_ stamp: WriteAuditStamp?) {
        lock.lock(); defer { lock.unlock() }
        record = stamp.flatMap { eligible($0) ? $0 : nil }
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        closed = true
        record = nil
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        record = nil
    }
}

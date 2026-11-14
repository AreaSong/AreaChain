import Foundation

final class SQLAuditTrace: @unchecked Sendable {
    enum Role: Sendable, Equatable { case readOnlyAdmission, writer }
    struct Entry: Sendable { let role: Role; let sql: String }
    struct Snapshot: Sendable { let entries: [Entry]; let truncated: Bool }
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var truncated = false

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return .init(entries: entries, truncated: truncated)
    }

    func record(_ sql: String, role: Role) {
        lock.lock(); defer { lock.unlock() }
        guard entries.count < 10_000 else { truncated = true; return }
        entries.append(.init(role: role, sql: sql))
    }
}

/// 只读观测当前临时连接的配置值，不暴露原生句柄或授予访问资格。
package struct TemporaryConnectionSettings: Equatable, Sendable {
    package let busyMilliseconds: Int
    package let journal: String
    package let synchronous: Int
    package let foreignKeys: Bool
}

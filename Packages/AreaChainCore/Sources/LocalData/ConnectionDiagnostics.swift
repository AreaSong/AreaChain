import Foundation

final class SQLAuditTrace: @unchecked Sendable {
    enum Role: Sendable, Equatable { case readOnlyAdmission, writer }
    struct Entry: Sendable { let role: Role; let sql: String }
    struct Snapshot: Sendable { let entries: [Entry]; let truncated: Bool }
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var truncated = false
    private var observer: (@Sendable (Entry) -> Void)?

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return .init(entries: entries, truncated: truncated)
    }

    func record(_ sql: String, role: Role) {
        let entry = Entry(role: role, sql: sql)
        lock.lock()
        if entries.count < 10_000 { entries.append(entry) }
        else { truncated = true }
        let observer = self.observer
        lock.unlock()
        observer?(entry)
    }

    func observe(_ callback: (@Sendable (Entry) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        observer = callback
    }
}

/// 只读观测当前临时连接的配置值，不暴露原生句柄或授予访问资格。
package struct TemporaryConnectionSettings: Equatable, Sendable {
    package let busyMilliseconds: Int
    package let journal: String
    package let synchronous: Int
    package let foreignKeys: Bool
}

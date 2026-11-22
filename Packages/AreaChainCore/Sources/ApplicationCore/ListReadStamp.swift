import Foundation

/// 分页只沿原存储连接及相同读观察继续，不把 SQLite 观察值持久化。
package struct ListReadStamp: Equatable, Sendable {
    package let connection: UUID
    package let externalVersion: Int64
    package let localChanges: Int64

    package init(connection: UUID, externalVersion: Int64, localChanges: Int64) {
        self.connection = connection; self.externalVersion = externalVersion; self.localChanges = localChanges
    }
}

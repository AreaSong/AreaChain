import Foundation

/// 合成会话的可编码事实；构造值不授予打开任意位置的资格。
public struct InteractiveQASessionMarker: Codable, Equatable, Sendable {
    public let schema: Int
    public let bundleIdentifier: String
    public let sessionID: UUID
    public let libraryID: UUID
    public let rootPath: String
    public init(schema: Int, bundleIdentifier: String, sessionID: UUID, libraryID: UUID, rootPath: String) {
        self.schema = schema; self.bundleIdentifier = bundleIdentifier; self.sessionID = sessionID
        self.libraryID = libraryID; self.rootPath = rootPath
    }
}

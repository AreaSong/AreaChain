import Darwin
import Foundation

/// 显式合成会话绑定独立 QA 身份；缺失或损坏时停止，不创建替代库。
struct InteractiveQASessionDescriptor: Codable, Equatable {
    let schema: Int
    let bundleIdentifier: String
    let sessionID: UUID
    let libraryID: UUID
    let rootPath: String

    enum Failure: Error { case invalidArguments, invalidSession }

    static func hasQAIntent(in arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.lowercased().hasPrefix("--qa") }
    }

    static func create(identifier: String, sessionID: UUID, temporary: URL = FileManager.default.temporaryDirectory) throws -> Self {
        guard identifier == "com.areachain.privacy-qa" || identifier.hasPrefix("com.areachain.privacy-qa.") else {
            throw Failure.invalidSession
        }
        let base = temporary.resolvingSymlinksInPath().standardizedFileURL
        let root = base.appendingPathComponent("AreaChain-QA-" + sessionID.uuidString)
        // mkdir 的 EEXIST 同样拒绝旧目录和链接；不清理或接管已有内容。
        guard root.path.withCString({ Darwin.mkdir($0, S_IRWXU) }) == 0,
              root.resolvingSymlinksInPath().deletingLastPathComponent() == base,
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw Failure.invalidSession
        }
        let value = Self(schema: 1, bundleIdentifier: identifier, sessionID: sessionID, libraryID: UUID(), rootPath: root.path)
        try JSONEncoder().encode(value).write(to: root.appendingPathComponent("session.json"), options: .withoutOverwriting)
        return value
    }

    static func request(in arguments: [String], identifier: String) throws -> Self {
        guard arguments.count == 3 else { throw Failure.invalidArguments }
        let createIndices = arguments.indices.filter { arguments[$0] == "--qa-create-session" }
        let path = try argument(in: arguments)
        if let path {
            guard createIndices.isEmpty else { throw Failure.invalidArguments }
            return try load(path: path, identifier: identifier)
        }
        guard createIndices.count == 1, let index = createIndices.first, index + 1 < arguments.count,
              let id = UUID(uuidString: arguments[index + 1]) else { throw Failure.invalidArguments }
        return try create(identifier: identifier, sessionID: id)
    }

    static func argument(in arguments: [String]) throws -> String? {
        let indices = arguments.indices.filter { arguments[$0] == "--qa-session" }
        guard !indices.isEmpty else { return nil }
        guard indices.count == 1, let index = indices.first, index + 1 < arguments.count,
              !arguments[index + 1].hasPrefix("--") else { throw Failure.invalidArguments }
        return arguments[index + 1]
    }

    static func load(path: String, identifier: String, temporary: URL = FileManager.default.temporaryDirectory) throws -> Self {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let root = file.deletingLastPathComponent()
        let base = temporary.resolvingSymlinksInPath().standardizedFileURL
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        guard file.lastPathComponent == "session.json", path.hasPrefix("/"),
              resolved.pathComponents.count == base.pathComponents.count + 1,
              resolved.pathComponents.starts(with: base.pathComponents),
              try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]).isSymbolicLink == false,
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]).isSymbolicLink == false,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 4096 else { throw Failure.invalidSession }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard value.schema == 1, value.bundleIdentifier == identifier,
              root.lastPathComponent == "AreaChain-QA-" + value.sessionID.uuidString,
              URL(fileURLWithPath: value.rootPath).resolvingSymlinksInPath().standardizedFileURL == resolved,
              identifier == "com.areachain.privacy-qa" || identifier.hasPrefix("com.areachain.privacy-qa.") else {
            throw Failure.invalidSession
        }
        return value
    }

    var root: URL { URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL }
}

import ApplicationCore
import Darwin
import Foundation
import LocalData

typealias InteractiveQASessionDescriptor = InteractiveQASessionMarker

/// 显式合成会话绑定独立QA身份；缺失或损坏时停止，不创建替代库。
extension InteractiveQASessionDescriptor {
    enum Failure: Error { case invalidArguments, invalidSession }

    static func hasQAIntent(in arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.lowercased().hasPrefix("--qa") }
    }
    static func create(identifier: String, sessionID: UUID, temporary: URL? = nil) throws -> Self {
        guard identifier == "com.areachain.privacy-qa" || identifier.hasPrefix("com.areachain.privacy-qa.") else { throw Failure.invalidSession }
        let root: URL
        if let temporary {
            root = temporary.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("AreaChain-QA-" + sessionID.uuidString)
        } else {
            try requireRuntimeIdentity(identifier)
            _ = try InteractiveQASessionLocation.createBase()
            root = try InteractiveQASessionLocation.sessionRoot(sessionID: sessionID)
        }
        // EEXIST同样拒绝旧目录和链接；不清理、迁移或接管已有内容。
        guard root.path.withCString({ Darwin.mkdir($0, S_IRWXU) }) == 0,
              root.resolvingSymlinksInPath().standardizedFileURL.path == root.standardizedFileURL.path,
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure.invalidSession }
        let value: Self
        if temporary != nil {
            value = .init(schema: 1, bundleIdentifier: identifier, sessionID: sessionID, libraryID: UUID(), rootPath: root.path)
        } else { value = try InteractiveQASessionLocation.marker(sessionID: sessionID, libraryID: UUID()) }
        try JSONEncoder().encode(value).write(to: root.appendingPathComponent("session.json"), options: .withoutOverwriting)
        return value
    }
    static func request(in arguments: [String], identifier: String) throws -> Self {
        guard arguments.count == 3 else { throw Failure.invalidArguments }
        let createIndices = arguments.indices.filter { arguments[$0] == "--qa-create-session" }
        if let path = try argument(in: arguments) {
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
    static func load(path: String, identifier: String, temporary: URL? = nil) throws -> Self {
        let file = URL(fileURLWithPath: path).standardizedFileURL, root = file.deletingLastPathComponent()
        guard file.lastPathComponent == "session.json", path.hasPrefix("/") else { throw Failure.invalidSession }
        guard let temporary else {
            try requireRuntimeIdentity(identifier)
            return try InteractiveQASessionLocation.loadSession(root: root)
        }
        // 仅既有隔离测试显式注入的base；运行时request没有任意路径或tmp回退分支。
        let base = temporary.resolvingSymlinksInPath().standardizedFileURL
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.pathComponents.count == base.pathComponents.count + 1,
              resolved.pathComponents.starts(with: base.pathComponents),
              try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]).isSymbolicLink == false,
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]).isSymbolicLink == false,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 4096 else { throw Failure.invalidSession }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard value.schema == 1, value.bundleIdentifier == identifier,
              root.lastPathComponent == "AreaChain-QA-" + value.sessionID.uuidString,
              URL(fileURLWithPath: value.rootPath).resolvingSymlinksInPath().standardizedFileURL.path == resolved.path,
              identifier == "com.areachain.privacy-qa" || identifier.hasPrefix("com.areachain.privacy-qa.") else { throw Failure.invalidSession }
        return value
    }
    private static func requireRuntimeIdentity(_ identifier: String) throws {
        #if AREACHAIN_QA && AREACHAIN_INTERACTIVE_QA
        guard Bundle.main.bundleIdentifier == identifier else { throw Failure.invalidSession }
        #else
        throw Failure.invalidSession
        #endif
    }

    func requireTestingTemporary(mismatch: any Error = Failure.invalidSession) throws {
        #if AREACHAIN_QA && !AREACHAIN_INTERACTIVE_QA
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard root.path.hasPrefix(temporary), Bundle.main.bundleIdentifier == bundleIdentifier,
              try Self.load(path: root.appendingPathComponent("session.json").path,
                            identifier: bundleIdentifier, temporary: root.deletingLastPathComponent()) == self else {
            throw mismatch
        }
        #else
        throw mismatch
        #endif
    }

    func resourceSources() throws -> URL {
        let directory = root.appendingPathComponent("ResourceSources", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let info = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              info.isSymbolicLink == false, info.isDirectory == true,
              directory.resolvingSymlinksInPath().deletingLastPathComponent() == root else { throw Failure.invalidSession }
        return directory
    }
    var root: URL { URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL }
}

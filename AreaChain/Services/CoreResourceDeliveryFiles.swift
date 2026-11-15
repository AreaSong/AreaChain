import ApplicationCore
import CryptoKit
import Darwin
import Foundation

enum CoreResourceDeliveryFailure: Error, Equatable {
    case unavailable, invalidInput, existingFile, changed, integrity, byteBudget, failed, uncertain
}
struct CoreResourceDeliveryPayload: Sendable {
    let source: any ResourceByteSource
    let byteCount: Int
    let digest: String
    let mediaType: String
}
struct CoreResourceDeliveryReceipt: Equatable, Sendable {
    let destination: String
    let byteCount: Int
    let digest: String
}

/// 仅显式QA的Exports；固定目录FD、独占临时文件和无覆盖link发布，不解释任意目的路径。
final class CoreResourceDeliveryFiles: @unchecked Sendable {
    private struct Identity { let device: dev_t; let inode: ino_t }
    private struct Intent {
        let name: String
        let count: Int
        let digest: String
        let stage: String
        let identity: Identity
    }
    let root: URL
    private let directory: Int32
    private let identity: Identity
    private let lock = NSLock()
    private var intents: [UUID: Intent] = [:]

    convenience init(session: InteractiveQASessionDescriptor) throws {
        let loaded = try InteractiveQASessionDescriptor.load(path: session.root.appendingPathComponent("session.json").path,
            identifier: session.bundleIdentifier)
        guard loaded == session else { throw CoreResourceDeliveryFailure.unavailable }
        try self.init(validatedSessionRoot: session.root)
    }
    static func testing(session: InteractiveQASessionDescriptor) throws -> CoreResourceDeliveryFiles {
        #if AREACHAIN_QA && !AREACHAIN_INTERACTIVE_QA
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard session.root.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(temporary),
              let identifier = Bundle.main.bundleIdentifier, session.bundleIdentifier == identifier,
              try InteractiveQASessionDescriptor.load(path: session.root.appendingPathComponent("session.json").path,
                  identifier: identifier, temporary: session.root.deletingLastPathComponent()) == session else {
            throw CoreResourceDeliveryFailure.unavailable
        }
        return try .init(validatedSessionRoot: session.root)
        #else
        throw CoreResourceDeliveryFailure.unavailable
        #endif
    }
    private init(validatedSessionRoot: URL) throws {
        let parent = try Self.openDirectory(validatedSessionRoot)
        defer { Darwin.close(parent) }
        if mkdirat(parent, "Exports", S_IRWXU) != 0, errno != EEXIST { throw CoreResourceDeliveryFailure.unavailable }
        root = validatedSessionRoot.appendingPathComponent("Exports", isDirectory: true).standardizedFileURL
        directory = try Self.openDirectory(root)
        var value = stat()
        guard fstat(directory, &value) == 0 else { Darwin.close(directory); throw CoreResourceDeliveryFailure.unavailable }
        identity = .init(device: value.st_dev, inode: value.st_ino)
    }
    deinit { Darwin.close(directory) }

    func write(_ id: UUID, name: String, payload: CoreResourceDeliveryPayload) throws -> CoreResourceDeliveryReceipt {
        lock.lock(); defer { lock.unlock() }
        try validate(name); try validateRoot()
        guard payload.source.byteCount == payload.byteCount, payload.byteCount >= 0 else { throw CoreResourceDeliveryFailure.integrity }
        if let existing = intents[id] {
            guard existing.name == name, existing.count == payload.byteCount, existing.digest == payload.digest else {
                throw CoreResourceDeliveryFailure.changed
            }
            if let receipt = try inspect(existing) { return receipt }
            try removeStage(existing); intents.removeValue(forKey: id)
        }
        var present = stat()
        guard fstatat(directory, name, &present, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw CoreResourceDeliveryFailure.existingFile
        }
        let stage = ".delivery-" + id.uuidString
        let descriptor = openat(directory, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CoreResourceDeliveryFailure.failed }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw CoreResourceDeliveryFailure.failed
        }
        let intent = Intent(name: name, count: payload.byteCount, digest: payload.digest, stage: stage,
            identity: .init(device: info.st_dev, inode: info.st_ino))
        intents[id] = intent
        var published = false
        do {
            try Self.stream(payload, into: descriptor)
            guard fsync(descriptor) == 0 else { throw CoreResourceDeliveryFailure.failed }
            try Task.checkCancellation()
            try validateRoot()
            guard linkat(directory, stage, directory, name, 0) == 0 else {
                throw errno == EEXIST ? CoreResourceDeliveryFailure.existingFile : CoreResourceDeliveryFailure.failed
            }
            published = true
            guard fsync(directory) == 0 else { throw CoreResourceDeliveryFailure.uncertain }
            try removeStage(intent)
            guard fsync(directory) == 0 else { throw CoreResourceDeliveryFailure.uncertain }
            guard let receipt = try inspect(intent) else { throw CoreResourceDeliveryFailure.uncertain }
            return receipt
        } catch {
            if published { throw CoreResourceDeliveryFailure.uncertain }
            try? removeStage(intent); intents.removeValue(forKey: id)
            throw error
        }
    }
    func resolve(_ id: UUID, name: String, payload: CoreResourceDeliveryPayload) throws -> CoreResourceDeliveryReceipt? {
        lock.lock(); defer { lock.unlock() }
        try validateRoot()
        guard let intent = intents[id] else { return nil }
        guard intent.name == name, intent.count == payload.byteCount, intent.digest == payload.digest else {
            throw CoreResourceDeliveryFailure.changed
        }
        return try inspect(intent)
    }
    private func inspect(_ intent: Intent) throws -> CoreResourceDeliveryReceipt? {
        let descriptor = openat(directory, intent.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }; throw CoreResourceDeliveryFailure.changed
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_dev == intent.identity.device, info.st_ino == intent.identity.inode,
              info.st_size == intent.count else { throw CoreResourceDeliveryFailure.changed }
        try removeStage(intent)
        guard fsync(directory) == 0, fstat(descriptor, &info) == 0, info.st_nlink == 1 else {
            throw CoreResourceDeliveryFailure.uncertain
        }
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw CoreResourceDeliveryFailure.failed }
        let source = CoreResourceFileSource(descriptor: duplicate, initial: info, filename: intent.name, mediaType: "application/octet-stream")
        defer { source.close() }
        let digest = try Self.digest(source, count: intent.count)
        guard digest == intent.digest else { throw CoreResourceDeliveryFailure.integrity }
        try validateRoot()
        return .init(destination: intent.name, byteCount: intent.count, digest: digest)
    }
    private func removeStage(_ intent: Intent) throws {
        var value = stat()
        if fstatat(directory, intent.stage, &value, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }; throw CoreResourceDeliveryFailure.failed
        }
        guard value.st_dev == intent.identity.device, value.st_ino == intent.identity.inode,
              value.st_mode & S_IFMT == S_IFREG else { throw CoreResourceDeliveryFailure.changed }
        guard unlinkat(directory, intent.stage, 0) == 0 else { throw CoreResourceDeliveryFailure.failed }
    }
    private func validateRoot() throws {
        let current = try Self.openDirectory(root); defer { Darwin.close(current) }
        var value = stat()
        guard fstat(current, &value) == 0, value.st_dev == identity.device, value.st_ino == identity.inode else {
            throw CoreResourceDeliveryFailure.changed
        }
    }
    private func validate(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count <= 240, !name.hasPrefix("."), !name.contains("/"),
              !name.contains("\\"), !name.contains("\0") else { throw CoreResourceDeliveryFailure.invalidInput }
    }
    private static func openDirectory(_ url: URL) throws -> Int32 {
        guard url.isFileURL, url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw CoreResourceDeliveryFailure.unavailable
        }
        var descriptor = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw CoreResourceDeliveryFailure.unavailable }
        do {
            for part in url.standardizedFileURL.pathComponents.dropFirst() {
                let next = openat(descriptor, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw CoreResourceDeliveryFailure.unavailable }
                Darwin.close(descriptor); descriptor = next
            }
            return descriptor
        } catch { Darwin.close(descriptor); throw error }
    }
    private static func stream(_ payload: CoreResourceDeliveryPayload, into descriptor: Int32) throws {
        var hasher = SHA256(), offset = 0
        while offset < payload.byteCount {
            try Task.checkCancellation()
            let count = min(1024 * 1024, payload.byteCount - offset)
            let data = try payload.source.read(offset: offset, maximumByteCount: count)
            guard !data.isEmpty, data.count <= count else { throw CoreResourceDeliveryFailure.integrity }
            try data.withUnsafeBytes { buffer in
                var written = 0
                while written < buffer.count {
                    let result = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: written), buffer.count - written)
                    if result < 0, errno == EINTR { continue }
                    guard result > 0 else { throw CoreResourceDeliveryFailure.failed }; written += result
                }
            }
            hasher.update(data: data); offset += data.count
        }
        guard try payload.source.read(offset: payload.byteCount, maximumByteCount: 1).isEmpty,
              hasher.finalize().map({ String(format: "%02x", $0) }).joined() == payload.digest else {
            throw CoreResourceDeliveryFailure.integrity
        }
    }
    private static func digest(_ source: any ResourceByteSource, count: Int) throws -> String {
        var hasher = SHA256(), offset = 0
        while offset < count {
            let bytes = try source.read(offset: offset, maximumByteCount: min(1024 * 1024, count - offset))
            guard !bytes.isEmpty else { throw CoreResourceDeliveryFailure.integrity }
            hasher.update(data: bytes); offset += bytes.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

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
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        do { return try source.read(offset: offset, maximumByteCount: maximumByteCount) }
        catch is CancellationError { throw CancellationError() }
        catch { throw CoreResourceDeliveryFailure.integrity }
    }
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
        var published = false
    }
    let root: URL
    private let directory: Int32
    private let identity: Identity
    private let lock = NSLock()
    private var intents: [UUID: Intent] = [:]

    convenience init(session: InteractiveQASessionDescriptor) throws {
        let loaded: InteractiveQASessionDescriptor
        do {
            loaded = try InteractiveQASessionDescriptor.load(path: session.root.appendingPathComponent("session.json").path,
                identifier: session.bundleIdentifier)
        } catch { Self.diagnose("descriptor-load", code: 0); throw error }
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
        if mkdirat(parent, "Exports", S_IRWXU) != 0, errno != EEXIST {
            Self.diagnose("mkdirat-Exports"); throw CoreResourceDeliveryFailure.unavailable
        }
        root = validatedSessionRoot.appendingPathComponent("Exports", isDirectory: true).standardizedFileURL
        directory = try Self.openDirectory(root)
        var value = stat()
        guard fstat(directory, &value) == 0 else {
            Self.diagnose("fstat-Exports"); Darwin.close(directory); throw CoreResourceDeliveryFailure.unavailable
        }
        identity = .init(device: value.st_dev, inode: value.st_ino)
    }
    deinit { Darwin.close(directory) }

    func write(_ id: UUID, name: String, payload: CoreResourceDeliveryPayload) throws -> CoreResourceDeliveryReceipt {
        lock.lock(); defer { lock.unlock() }
        try validate(name); try validateRoot()
        guard payload.source.byteCount == payload.byteCount, payload.byteCount >= 0 else { throw CoreResourceDeliveryFailure.integrity }
        if let existing = intents[id] {
            guard existing.name == name, existing.count == payload.byteCount, existing.digest == payload.digest else {
                throw CoreResourceDeliveryFailure.invalidInput
            }
            if let receipt = try inspect(existing) { return receipt }
            try removeStage(existing); intents.removeValue(forKey: id)
        }
        var present = stat()
        if fstatat(directory, name, &present, AT_SYMLINK_NOFOLLOW) == 0 { throw CoreResourceDeliveryFailure.existingFile }
        guard errno == ENOENT else { throw CoreResourceDeliveryFailure.unavailable }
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
            var publishedIntent = intent; publishedIntent.published = true; intents[id] = publishedIntent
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
            throw CoreResourceDeliveryFailure.invalidInput
        }
        return try inspect(intent)
    }
    private func inspect(_ intent: Intent) throws -> CoreResourceDeliveryReceipt? {
        let descriptor = openat(directory, intent.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT, !intent.published { return nil }
            if errno == ENOENT || errno == ELOOP { throw CoreResourceDeliveryFailure.changed }
            throw CoreResourceDeliveryFailure.unavailable
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw CoreResourceDeliveryFailure.unavailable }
        guard info.st_mode & S_IFMT == S_IFREG,
              info.st_dev == intent.identity.device, info.st_ino == intent.identity.inode,
              info.st_size == intent.count else { throw CoreResourceDeliveryFailure.changed }
        try removeStage(intent)
        guard fsync(directory) == 0, fstat(descriptor, &info) == 0 else {
            throw CoreResourceDeliveryFailure.uncertain
        }
        guard info.st_nlink == 1 else { throw CoreResourceDeliveryFailure.changed }
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw CoreResourceDeliveryFailure.failed }
        let source = CoreResourceFileSource(descriptor: duplicate, initial: info, filename: intent.name, mediaType: "application/octet-stream")
        defer { source.close() }
        let digest: String
        do { digest = try Self.digest(source, count: intent.count) }
        catch CoreResourceSourceError.changed {
            var current = stat()
            guard fstat(descriptor, &current) == 0 else { throw CoreResourceDeliveryFailure.unavailable }
            guard current.st_dev == info.st_dev, current.st_ino == info.st_ino, current.st_size == info.st_size, current.st_nlink == 1,
                  current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec, current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec,
                  current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec, current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec else {
                throw CoreResourceDeliveryFailure.changed
            }
            throw CoreResourceDeliveryFailure.unavailable
        }
        guard digest == intent.digest else { throw CoreResourceDeliveryFailure.changed }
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
        let current: Int32
        do { current = try Self.openDirectory(root) }
        catch {
            var value = stat()
            let result = lstat(root.path, &value)
            if (result != 0 && errno == ENOENT) || (result == 0 &&
                (value.st_mode & S_IFMT != S_IFDIR || value.st_dev != identity.device || value.st_ino != identity.inode ||
                 root.resolvingSymlinksInPath().standardizedFileURL.path != root.path)) { throw CoreResourceDeliveryFailure.changed }
            throw error
        }
        defer { Darwin.close(current) }
        var value = stat()
        guard fstat(current, &value) == 0 else { throw CoreResourceDeliveryFailure.unavailable }
        guard value.st_dev == identity.device, value.st_ino == identity.inode else {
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
        // 沙盒只需搜索祖先，不请求读取/枚举其它目录；最终自有叶目录仍持可sync的读FD。
        var descriptor = Darwin.open("/", O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { Self.diagnose("open-root"); throw CoreResourceDeliveryFailure.unavailable }
        do {
            let parts = Array(url.standardizedFileURL.pathComponents.dropFirst())
            for (index, part) in parts.enumerated() {
                let access = index == parts.count - 1 ? O_RDONLY | O_DIRECTORY : O_SEARCH
                let next = openat(descriptor, part, access | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else {
                    Self.diagnose("openat-directory", component: index); throw CoreResourceDeliveryFailure.unavailable
                }
                Darwin.close(descriptor); descriptor = next
            }
            return descriptor
        } catch { Darwin.close(descriptor); throw error }
    }
    private static func diagnose(_ operation: String, component: Int = -1, code: Int32 = errno) {
        #if AREACHAIN_QA
        // 仅稳定调用类别、序号及errno，不记录目录名、资源名或正文。
        fputs("AreaChain delivery unavailable: \(operation) component=\(component) errno=\(code)\n", stderr)
        #endif
    }
    private static func stream(_ payload: CoreResourceDeliveryPayload, into descriptor: Int32) throws {
        var hasher = SHA256(), offset = 0
        while offset < payload.byteCount {
            try Task.checkCancellation()
            let count = min(1024 * 1024, payload.byteCount - offset)
            let data = try payload.read(offset: offset, maximumByteCount: count)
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
        guard try payload.read(offset: payload.byteCount, maximumByteCount: 1).isEmpty,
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

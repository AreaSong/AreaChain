import ApplicationCore
import CoreContracts
import CryptoKit
import Darwin
import Domain
import Foundation
import TaskStoreCoding

/// 受管字节路径不出端口；暂存不等于发布，只有明确提交才建立逻辑资源。
struct ResourceByteStore: Sendable {
    let root: URL
    let scope: LibraryScope
    private let managedRoot: ManagedStoreFile?
    private let chunkSize = 1024 * 1024
    init(root: URL, scope: LibraryScope, managedRoot: ManagedStoreFile? = nil) {
        self.root = root; self.scope = scope; self.managedRoot = managedRoot
    }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    func openVersion(_ version: ResourceContentVersion, maximumByteCount: Int = .max) throws -> ResourceVersionRead {
        guard version.byteCount <= maximumByteCount else { throw ResourceValidation.byteBudget }
        guard FileManager.default.fileExists(atPath: root.path) else { throw ResourceValidation.missingBytes }
        let url = try blobURL(version)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ResourceValidation.missingBytes }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let source: ManagedVersionSource
        do { source = try ManagedVersionSource(descriptor: descriptor, byteCount: version.byteCount) }
        catch { _ = Darwin.close(descriptor); throw error }
        var hash = SHA256(), offset = 0
        while offset < source.byteCount {
            let data = try source.read(offset: offset, maximumByteCount: min(chunkSize, source.byteCount - offset))
            guard !data.isEmpty else { throw ResourceValidation.corruptBytes }
            hash.update(data: data); offset += data.count
        }
        guard try source.read(offset: offset, maximumByteCount: 1).isEmpty,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == version.digest else { throw ResourceValidation.corruptBytes }
        return .init(content: version, source: source)
    }

    func stage(_ input: ResourceStageInput, expected: ResourceContentVersion? = nil) throws -> ResourceContentVersion {
        guard input.data.count <= ResourceStageInput.maximumInlineByteCount else { throw ResourceValidation.byteBudget }
        return try stage(.init(request: input.request, version: input.version, filename: input.filename,
            mediaType: input.mediaType, source: InlineSource(data: input.data), capture: input.capture), expected: expected)
    }
    func stage(_ input: ResourceStreamStageInput, expected: ResourceContentVersion? = nil) throws -> ResourceContentVersion {
        guard input.request.library == scope.library, input.version.object.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        let declaredByteCount = input.source.byteCount
        guard declaredByteCount >= 0 else { throw ResourceValidation.invalidVersion }
        try ensureDirectory()
        let temporary = try checkedURL("pending-" + UUID().uuidString)
        try Data().write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let writer = try FileHandle(forWritingTo: temporary)
        defer { try? writer.close() }
        var hash = SHA256(), offset = 0
        while offset < declaredByteCount {
            let maximum = min(chunkSize, declaredByteCount - offset)
            let chunk = try input.source.read(offset: offset, maximumByteCount: maximum)
            guard !chunk.isEmpty, chunk.count <= maximum else { throw ResourceValidation.invalidVersion }
            try writer.write(contentsOf: chunk); hash.update(data: chunk); offset += chunk.count
        }
        guard try input.source.read(offset: offset, maximumByteCount: 1).isEmpty else { throw ResourceValidation.invalidVersion }
        try writer.synchronize(); try synchronize(temporary)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let version = try ResourceContentVersion(reference: input.version, filename: input.filename,
            mediaType: input.mediaType, byteCount: offset, digest: digest, capture: input.capture)
        // 冻结批次的完整descriptor必须在任何关联发布前匹配；坏首次stage不能占据原request。
        if let expected, expected != version { throw ResourceValidation.corruptBytes }
        let target = try blobURL(version)
        if FileManager.default.fileExists(atPath: target.path) { _ = try read(version) }
        else {
            do { try FileManager.default.linkItem(at: temporary, to: target) }
            catch { guard FileManager.default.fileExists(atPath: target.path) else { throw error } }
        }
        _ = try read(version); try synchronize(target); try synchronize(root)
        let association = try associationURL(input.request), encoded = try ResourceSnapshotCoding.encode(version)
        if FileManager.default.fileExists(atPath: association.path) {
            guard try matches(encoded, at: association) else { throw ResourceValidation.invalidVersion }
        } else { try publish(encoded, at: association) }
        // 只删除本操作的临时硬链接；未登记的正式字节和其它stage保留供恢复，不按零引用清理。
        try FileManager.default.removeItem(at: temporary)
        return version
    }
    func hasStage(_ version: ResourceContentVersion, request: CommitRequestRef) throws -> Bool {
        guard FileManager.default.fileExists(atPath: root.path) else { return false }
        let association = try associationURL(request)
        guard FileManager.default.fileExists(atPath: association.path) else { return false }
        try validateStage(version, request: request); return true
    }
    func validateStage(_ version: ResourceContentVersion, request: CommitRequestRef) throws {
        let association = try associationURL(request)
        guard FileManager.default.fileExists(atPath: association.path),
              try matches(ResourceSnapshotCoding.encode(version), at: association) else { throw ResourceValidation.invalidVersion }
        _ = try read(version)
    }
    func read(_ version: ResourceContentVersion) throws -> Data? {
        guard FileManager.default.fileExists(atPath: root.path) else { throw ResourceValidation.missingBytes }
        let url = try blobURL(version)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ResourceValidation.missingBytes }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.fileSize == version.byteCount else { throw ResourceValidation.corruptBytes }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var actual = stat()
        guard fstat(descriptor, &actual) == 0, actual.st_mode & S_IFMT == S_IFREG, actual.st_size == version.byteCount else {
            _ = Darwin.close(descriptor); throw ResourceValidation.corruptBytes
        }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var hash = SHA256(), count = 0
        var inline: Data? = version.byteCount <= ResourceStageInput.maximumInlineByteCount ? Data() : nil
        while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
            guard chunk.count <= version.byteCount - count else { throw ResourceValidation.corruptBytes }
            hash.update(data: chunk); count += chunk.count; inline?.append(chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard count == version.byteCount, digest == version.digest else { throw ResourceValidation.corruptBytes }
        return inline
    }
    private func ensureDirectory() throws {
        if managedRoot != nil { try validateDirectory(); return }
        if !FileManager.default.fileExists(atPath: root.path) {
            do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
            catch { guard FileManager.default.fileExists(atPath: root.path) else { throw error } }
            try synchronize(root.deletingLastPathComponent())
        }
        try validateDirectory()
    }
    private func validateDirectory() throws {
        if let managedRoot {
            do { try managedRoot.verify() } catch { throw ResourceValidation.invalidLocation }
            return
        }
        guard root.resolvingSymlinksInPath().standardizedFileURL.path == root.standardizedFileURL.path,
              (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw ResourceValidation.invalidLocation }
    }
    private func checkedURL(_ name: String) throws -> URL {
        try validateDirectory()
        let value = root.appendingPathComponent(name)
        guard value.deletingLastPathComponent().path == root.path else { throw ResourceValidation.invalidLocation }
        if let managedRoot {
            do { try ManagedStoreFiles.verifyOptionalRegularFile(name, in: managedRoot) }
            catch { throw ResourceValidation.invalidLocation }
        } else if value.resolvingSymlinksInPath().standardizedFileURL.path != value.standardizedFileURL.path {
            throw ResourceValidation.invalidLocation
        }
        return value
    }
    private func blobURL(_ version: ResourceContentVersion) throws -> URL {
        guard version.reference.object.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try checkedURL("blob-" + version.digest)
    }
    private func associationURL(_ request: CommitRequestRef) throws -> URL {
        guard request.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try checkedURL("stage-" + request.invocation.rawValue.uuidString + "-" + request.request.rawValue.uuidString)
    }
    private func publish(_ data: Data, at destination: URL) throws {
        let temporary = try checkedURL("pending-" + UUID().uuidString)
        try data.write(to: temporary, options: .withoutOverwriting); try synchronize(temporary)
        do { try FileManager.default.linkItem(at: temporary, to: destination) }
        catch {
            guard FileManager.default.fileExists(atPath: destination.path), try matches(data, at: destination) else { throw error }
        }
        try synchronize(root); try FileManager.default.removeItem(at: temporary)
    }
    private func synchronize(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = Darwin.close(descriptor) }
        var actual = stat()
        guard fstat(descriptor, &actual) == 0, [S_IFREG, S_IFDIR].contains(actual.st_mode & S_IFMT) else {
            throw ResourceValidation.invalidLocation
        }
        try ManagedStoreFiles.synchronize(descriptor)
    }
    private func matches(_ expected: Data, at url: URL) throws -> Bool {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let source: ManagedVersionSource
        do { source = try .init(descriptor: descriptor, byteCount: expected.count) }
        catch { _ = Darwin.close(descriptor); throw error }
        var offset = 0
        while offset < expected.count {
            let count = min(chunkSize, expected.count - offset)
            guard try source.read(offset: offset, maximumByteCount: count) == expected.subdata(in: offset..<offset + count) else { return false }
            offset += count
        }
        return try source.read(offset: offset, maximumByteCount: 1).isEmpty
    }
}

/// FD在完整hash之前捕获，后续只在同一FD上pread；同长度修改也核mtime/ctime，不能重开路径冒充同版本。
private final class ManagedVersionSource: ResourceByteSource, @unchecked Sendable {
    let byteCount: Int
    private let descriptor: Int32
    private let captured: stat
    private let lock = NSLock()
    init(descriptor: Int32, byteCount: Int) throws {
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_mode & S_IFMT == S_IFREG, value.st_size == byteCount else {
            throw ResourceValidation.corruptBytes
        }
        self.descriptor = descriptor; self.byteCount = byteCount; captured = value
    }
    deinit { _ = Darwin.close(descriptor) }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard offset >= 0, offset <= byteCount, (1...ResourceVersionRead.maximumReadByteCount).contains(maximumByteCount) else {
            throw ResourceValidation.byteBudget
        }
        try validate()
        let count = min(maximumByteCount, byteCount - offset)
        var data = Data(count: count), received = 0
        while received < count {
            let size = data.withUnsafeMutableBytes { raw in
                Darwin.pread(descriptor, raw.baseAddress!.advanced(by: received), count - received, off_t(offset + received))
            }
            if size < 0, errno == EINTR { continue }
            guard size > 0 else { throw ResourceValidation.corruptBytes }; received += size
        }
        try validate(); return data
    }
    private func validate() throws {
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_dev == captured.st_dev, value.st_ino == captured.st_ino,
              value.st_size == captured.st_size, value.st_mode == captured.st_mode,
              value.st_mtimespec.tv_sec == captured.st_mtimespec.tv_sec, value.st_mtimespec.tv_nsec == captured.st_mtimespec.tv_nsec,
              value.st_ctimespec.tv_sec == captured.st_ctimespec.tv_sec, value.st_ctimespec.tv_nsec == captured.st_ctimespec.tv_nsec else {
            throw ResourceValidation.corruptBytes
        }
    }
}

private struct InlineSource: ResourceByteSource {
    let data: Data
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw ResourceValidation.invalidVersion }
        return data.subdata(in: offset..<min(offset + maximumByteCount, data.count))
    }
}

import ApplicationCore
import Darwin
import Foundation
import UniformTypeIdentifiers

struct CoreResourceSourceInput: Equatable, Sendable {
    let filename: String
    let mediaType: String
    let data: Data
}
enum CoreResourceSourceError: Error { case outsideRoot, unsafeSource, unavailable, changed, inlineBudget }

/// QA只读显式来源根；逐层openat拒链接，原名仅展示，FD/byte source不代表资源授权。
struct CoreResourceSourceReader: Sendable {
    let root: URL
    private let declaredRoot: URL
    let maximumInlineBytes: Int
    init(root: URL, maximumInlineBytes: Int = ResourceStageInput.maximumInlineByteCount) {
        declaredRoot = root.standardizedFileURL
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.maximumInlineBytes = maximumInlineBytes
    }

    func open(_ source: URL) throws -> CoreResourceFileSource {
        try Task.checkCancellation()
        guard source.isFileURL else { throw CoreResourceSourceError.unsafeSource }
        let components = source.standardizedFileURL.pathComponents
        let prefixes = [declaredRoot.pathComponents, root.pathComponents]
        guard let prefix = prefixes.first(where: { components.starts(with: $0) && components.count > $0.count }) else {
            throw CoreResourceSourceError.outsideRoot
        }
        let relative = Array(components.dropFirst(prefix.count))
        guard let leaf = relative.last, !leaf.isEmpty else { throw CoreResourceSourceError.unsafeSource }
        let base = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard base >= 0 else { throw CoreResourceSourceError.unavailable }
        defer { Darwin.close(base) }
        var directory = base, opened: [Int32] = []
        defer { opened.reversed().forEach { Darwin.close($0) } }
        for component in relative.dropLast() {
            let next = Darwin.openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw CoreResourceSourceError.unsafeSource }
            opened.append(next); directory = next
        }
        let descriptor = Darwin.openat(directory, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw CoreResourceSourceError.unavailable }
        var transferred = false
        defer { if !transferred { Darwin.close(descriptor) } }
        var initial = stat()
        guard fstat(descriptor, &initial) == 0, initial.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              initial.st_nlink == 1, initial.st_size >= 0, initial.st_size <= Int.max else { throw CoreResourceSourceError.unsafeSource }
        let mediaType = UTType(filenameExtension: source.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let result = CoreResourceFileSource(descriptor: descriptor, initial: initial, filename: leaf, mediaType: mediaType)
        transferred = true; return result
    }

    /// 仅供有界内存消费者；大文件仍通过open返回的固定分块来源导入。
    func readInline(_ url: URL) throws -> CoreResourceSourceInput {
        let source = try open(url); defer { source.close() }
        guard maximumInlineBytes >= 0, source.byteCount <= maximumInlineBytes else { throw CoreResourceSourceError.inlineBudget }
        var bytes = Data()
        while bytes.count < source.byteCount {
            let chunk = try source.read(offset: bytes.count, maximumByteCount: 1024 * 1024)
            guard !chunk.isEmpty else { throw CoreResourceSourceError.changed }
            bytes.append(chunk)
        }
        _ = try source.read(offset: source.byteCount, maximumByteCount: 1)
        return .init(filename: source.filename, mediaType: source.mediaType, data: bytes)
    }
}

/// pread不共享游标；每次核固定文件身份/时刻/长度，不在重试时悄悄读取换掉的路径。
final class CoreResourceFileSource: ResourceByteSource, @unchecked Sendable {
    let filename: String
    let mediaType: String
    let byteCount: Int
    private let initial: stat
    /// 冻结的来源事实用于原请求重开核对，不授予路径访问资格或证明当前仍可读。
    var frozenIdentity: String {
        "\(initial.st_dev):\(initial.st_ino):\(initial.st_size):" +
            "\(initial.st_mtimespec.tv_sec):\(initial.st_mtimespec.tv_nsec):" +
            "\(initial.st_ctimespec.tv_sec):\(initial.st_ctimespec.tv_nsec)"
    }
    private let lock = NSLock()
    private var descriptor: Int32
    init(descriptor: Int32, initial: stat, filename: String, mediaType: String) {
        self.descriptor = descriptor; self.initial = initial
        self.filename = filename; self.mediaType = mediaType; byteCount = Int(initial.st_size)
    }
    deinit { close() }
    func close() { lock.lock(); defer { lock.unlock() }; if descriptor >= 0 { Darwin.close(descriptor); descriptor = -1 } }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        try Task.checkCancellation()
        lock.lock(); defer { lock.unlock() }
        guard descriptor >= 0 else { throw CoreResourceSourceError.unavailable }
        guard offset >= 0, offset <= byteCount, maximumByteCount > 0 else { throw CoreResourceSourceError.unsafeSource }
        try verify()
        let count = min(maximumByteCount, byteCount - offset, 1024 * 1024)
        var bytes = Data(count: count)
        if count > 0 {
            let read = bytes.withUnsafeMutableBytes { buffer in Darwin.pread(descriptor, buffer.baseAddress!, count, off_t(offset)) }
            guard read > 0 else { throw CoreResourceSourceError.unavailable }
            bytes.count = read
        }
        try Task.checkCancellation(); try verify()
        return bytes
    }
    private func verify() throws {
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_nlink == 1, value.st_dev == initial.st_dev,
              value.st_ino == initial.st_ino, value.st_size == initial.st_size,
              value.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec, value.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
              value.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec, value.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else {
            throw CoreResourceSourceError.changed
        }
    }
}

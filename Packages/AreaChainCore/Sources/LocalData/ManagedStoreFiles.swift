import Darwin
import Foundation

/// 持有描述符核对路径上的对象身份；SQLite 仍使用标准 VFS 和原数据库文件。
final class ManagedStoreFile: Sendable {
    let descriptor: Int32
    let url: URL
    private let device: dev_t
    private let inode: ino_t

    init(descriptor: Int32, url: URL, directory: Bool) throws {
        var state = stat()
        guard fstat(descriptor, &state) == 0,
              state.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              directory || state.st_nlink == 1 else {
            Darwin.close(descriptor); throw OrdinaryLocalLibraryError.invalidLocation
        }
        self.descriptor = descriptor; self.url = url
        device = state.st_dev; inode = state.st_ino
    }
    deinit { Darwin.close(descriptor) }

    func verify(_ location: URL? = nil) throws {
        var state = stat()
        guard lstat((location ?? url).path, &state) == 0, state.st_dev == device, state.st_ino == inode,
              state.st_mode & S_IFMT == S_IFDIR || state.st_mode & S_IFMT == S_IFREG && state.st_nlink == 1 else {
            throw OrdinaryLocalLibraryError.changedLocation
        }
    }

    func lock() throws {
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw OrdinaryLocalLibraryError.busy }
            throw ManagedStoreFiles.posixError()
        }
    }
    func unlock() { _ = flock(descriptor, LOCK_UN) }
    func synchronize() throws { try ManagedStoreFiles.synchronize(descriptor) }

    func isPrivate() -> Bool {
        var state = stat()
        return fstat(descriptor, &state) == 0 && state.st_uid == geteuid() && state.st_mode & 0o077 == 0
    }

    fileprivate func prefix(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, 0) }
        guard read >= 0 else { throw ManagedStoreFiles.posixError() }
        return data.prefix(read)
    }

    fileprivate func matches(_ entry: ManagedStoreEntry) -> Bool { entry.device == device && entry.inode == inode }
}

/// 对 SQLite 文件只记 stat；关闭同 inode 的外部描述符会释放 SQLite 持有的进程锁。
struct ManagedStoreEntry: Sendable {
    let url: URL
    let byteCount: Int64
    let isPrivate: Bool
    fileprivate let device: dev_t
    fileprivate let inode: ino_t

    fileprivate init(url: URL, state: stat) {
        self.url = url; byteCount = state.st_size
        isPrivate = state.st_uid == geteuid() && state.st_mode & 0o077 == 0
        device = state.st_dev; inode = state.st_ino
    }

    func verify(in parent: ManagedStoreFile) throws {
        guard let current = try ManagedStoreFiles.entry(url.lastPathComponent, in: parent),
              current.device == device, current.inode == inode else { throw OrdinaryLocalLibraryError.changedLocation }
    }
}

enum ManagedStoreFiles {
    static func canonicalSystemPath(_ url: URL) throws -> String {
        guard let path = realpath(url.path, nil) else { throw posixError() }
        defer { free(path) }
        return String(cString: path)
    }

    static func openRoot(_ root: URL) throws -> ManagedStoreFile {
        let components = try absoluteComponents(root)
        var directory = try opened(Darwin.open("/", O_SEARCH | O_NOFOLLOW | O_CLOEXEC), at: URL(fileURLWithPath: "/"), directory: true)
        for (index, name) in components.enumerated() {
            let access = index == components.count - 1 ? O_RDONLY | O_DIRECTORY : O_SEARCH
            let descriptor = openat(directory.descriptor, name, access | O_NOFOLLOW | O_CLOEXEC)
            if descriptor < 0, errno == ENOENT { throw OrdinaryLocalLibraryError.missingLibrary }
            directory = try opened(descriptor, at: directory.url.appendingPathComponent(name, isDirectory: true), directory: true)
        }
        try directory.verify()
        return directory
    }

    static func absoluteComponents(_ location: URL) throws -> [String] {
        let path = location.path
        let names = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard location.isFileURL, (location.host ?? "").isEmpty, path.hasPrefix("/"), !path.contains("\0"),
              names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw OrdinaryLocalLibraryError.invalidLocation
        }
        return names
    }

    static func childDirectory(_ name: String, in parent: ManagedStoreFile, create: Bool,
                               requirePrivate: Bool = true) throws -> ManagedStoreFile? {
        try parent.verify()
        var descriptor = openat(parent.descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT, create {
            let made = mkdirat(parent.descriptor, name, 0o700)
            guard made == 0 || errno == EEXIST else { throw posixError() }
            if made == 0 { try parent.synchronize() }
            descriptor = openat(parent.descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        if descriptor < 0, errno == ENOENT { return nil }
        let directory = try opened(descriptor, at: parent.url.appendingPathComponent(name, isDirectory: true), directory: true)
        guard !requirePrivate || directory.isPrivate() else { throw OrdinaryLocalLibraryError.invalidLocation }
        try directory.verify()
        return directory
    }

    static func entry(_ name: String, in parent: ManagedStoreFile) throws -> ManagedStoreEntry? {
        try parent.verify()
        var state = stat()
        if fstatat(parent.descriptor, name, &state, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        guard state.st_mode & S_IFMT == S_IFREG, state.st_nlink == 1 else { throw OrdinaryLocalLibraryError.invalidLocation }
        return .init(url: parent.url.appendingPathComponent(name), state: state)
    }

    // 调用前确认该库尚未建立或已关闭 SQLite 连接。
    static func readPrefix(_ count: Int, of entry: ManagedStoreEntry, in parent: ManagedStoreFile) throws -> Data {
        try openForFileIO(entry, in: parent).prefix(count)
    }

    static func synchronizeClosedFile(_ entry: ManagedStoreEntry, in parent: ManagedStoreFile) throws {
        try openForFileIO(entry, in: parent).synchronize()
    }

    private static func openForFileIO(_ entry: ManagedStoreEntry, in parent: ManagedStoreFile) throws -> ManagedStoreFile {
        try entry.verify(in: parent)
        let descriptor = openat(parent.descriptor, entry.url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        let file = try opened(descriptor, at: entry.url, directory: false)
        guard file.matches(entry) else { throw OrdinaryLocalLibraryError.changedLocation }
        return file
    }

    static func verifyOptionalRegularFile(_ name: String, in parent: ManagedStoreFile) throws {
        var state = stat()
        if fstatat(parent.descriptor, name, &state, AT_SYMLINK_NOFOLLOW) == 0 {
            guard state.st_mode & S_IFMT == S_IFREG else { throw OrdinaryLocalLibraryError.invalidLocation }
        } else if errno != ENOENT { throw posixError() }
    }

    static func createEmptyFile(_ name: String, in parent: ManagedStoreFile) throws {
        try parent.verify()
        let descriptor = openat(parent.descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        let file = try opened(descriptor, at: parent.url.appendingPathComponent(name), directory: false)
        try file.verify(); try file.synchronize(); try parent.synchronize()
    }

    #if os(macOS)
    static func publish(_ stage: String, as name: String, in parent: ManagedStoreFile) throws {
        try parent.verify()
        guard renameatx_np(parent.descriptor, stage, parent.descriptor, name, UInt32(RENAME_EXCL)) == 0 else {
            throw posixError()
        }
        // 同一父目录内发布，成功返回前同步该目录。
        try parent.synchronize()
    }
    #endif

    static func synchronize(_ descriptor: Int32) throws {
        guard Darwin.fsync(descriptor) == 0 else { throw posixError() }
    }

    static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private static func opened(_ descriptor: Int32, at url: URL, directory: Bool) throws -> ManagedStoreFile {
        guard descriptor >= 0 else {
            if errno == ELOOP || errno == ENOTDIR { throw OrdinaryLocalLibraryError.invalidLocation }
            throw posixError()
        }
        return try .init(descriptor: descriptor, url: url, directory: directory)
    }
}

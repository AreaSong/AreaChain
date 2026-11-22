import Darwin
import Foundation

enum ProjectDiagnosticFailure: Error, Equatable {
    case unavailable, invalidInput, existingFile, failed, uncertain, noReport, changed, cancelled
}

struct ProjectDiagnosticFiles {
    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    struct Receipt {
        fileprivate let name: String
        fileprivate let directory: Identity
        fileprivate let file: Identity
        fileprivate let bytes: Data
    }

    static let folderName = "Diagnostic Reports"
    private let support: URL
    private var root: URL { support.appendingPathComponent(Self.folderName, isDirectory: true) }

    init(applicationSupport: URL) { support = applicationSupport }

    static func applicationFiles() throws -> Self {
        guard AppStartup.policy == .application, let bundleID = AppStartup.evidence.bundleIdentifier,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              support.pathComponents.suffix(6).elementsEqual(["Library", "Containers", bundleID, "Data", "Library", "Application Support"]) else {
            throw ProjectDiagnosticFailure.unavailable
        }
        return .init(applicationSupport: support)
    }

    func write(_ bytes: Data, id: UUID = UUID()) throws -> Receipt {
        guard !bytes.isEmpty, bytes.count <= 8_192 else { throw ProjectDiagnosticFailure.invalidInput }
        let directory = try openReports(create: true)
        defer { Darwin.close(directory) }
        let folder = try identity(of: directory)
        let name = "areachain-diagnostics-" + id.uuidString.lowercased() + ".txt"
        var existing = stat()
        if fstatat(directory, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 { throw ProjectDiagnosticFailure.existingFile }
        guard errno == ENOENT else { throw ProjectDiagnosticFailure.unavailable }
        let stage = ".report-" + UUID().uuidString
        let output = openat(directory, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw ProjectDiagnosticFailure.failed }
        defer { Darwin.close(output) }
        let created = try identity(of: output)
        var published = false
        defer { if !published { removeStage(stage, identity: created, in: directory) } }
        do { try AppFileIO.writeAll(bytes, into: output) }
        catch { throw ProjectDiagnosticFailure.failed }
        guard fsync(output) == 0 else { throw ProjectDiagnosticFailure.failed }
        try verifyRoot(folder)
        try verifyEntry(stage, identity: created, in: directory)
        guard renameatx_np(directory, stage, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? ProjectDiagnosticFailure.existingFile : ProjectDiagnosticFailure.failed
        }
        published = true
        let receipt = Receipt(name: name, directory: folder, file: created, bytes: bytes)
        do {
            guard fsync(directory) == 0 else { throw ProjectDiagnosticFailure.uncertain }
            try verify(receipt, in: directory)
            try verifyRoot(folder)
        } catch { throw ProjectDiagnosticFailure.uncertain }
        return receipt
    }

    func reveal(_ receipt: Receipt, using display: (URL) -> Void) throws {
        let directory = try openReports(create: false)
        defer { Darwin.close(directory) }
        guard try identity(of: directory) == receipt.directory else { throw ProjectDiagnosticFailure.changed }
        try verify(receipt, in: directory)
        try verifyRoot(receipt.directory)
        display(root.appendingPathComponent(receipt.name, isDirectory: false))
    }

    private func openReports(create: Bool) throws -> Int32 {
        let library: Int32
        do { library = try AppFileIO.openDirectory(support.deletingLastPathComponent()) }
        catch { throw ProjectDiagnosticFailure.unavailable }
        defer { Darwin.close(library) }
        let applicationSupport = try openChild(support.lastPathComponent, in: library, create: create, privateOnly: false)
        defer { Darwin.close(applicationSupport) }
        return try openChild(Self.folderName, in: applicationSupport, create: create, privateOnly: true)
    }

    private func openChild(_ name: String, in parent: Int32, create: Bool, privateOnly: Bool) throws -> Int32 {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw ProjectDiagnosticFailure.unavailable
        }
        if create {
            if mkdirat(parent, name, 0o700) == 0 {
                guard fsync(parent) == 0 else { throw ProjectDiagnosticFailure.unavailable }
            } else if errno != EEXIST { throw ProjectDiagnosticFailure.unavailable }
        }
        let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw ProjectDiagnosticFailure.unavailable }
        var info = stat()
        let unsafePermissions: mode_t = privateOnly ? 0o077 : 0o022
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(), info.st_mode & unsafePermissions == 0 else {
            Darwin.close(directory); throw ProjectDiagnosticFailure.unavailable
        }
        return directory
    }

    private func identity(of descriptor: Int32) throws -> Identity {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw ProjectDiagnosticFailure.unavailable }
        return Identity(info)
    }

    private func verifyRoot(_ expected: Identity) throws {
        let current = try openReports(create: false)
        defer { Darwin.close(current) }
        guard try identity(of: current) == expected else { throw ProjectDiagnosticFailure.changed }
    }

    private func verifyEntry(_ name: String, identity: Identity, in directory: Int32) throws {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, Identity(info) == identity,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw ProjectDiagnosticFailure.changed }
    }

    private func removeStage(_ name: String, identity: Identity, in directory: Int32) {
        guard (try? verifyEntry(name, identity: identity, in: directory)) != nil else { return }
        _ = unlinkat(directory, name, 0)
    }

    private func verify(_ receipt: Receipt, in directory: Int32) throws {
        let descriptor = openat(directory, receipt.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ProjectDiagnosticFailure.changed }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var current = stat()
        guard fstat(descriptor, &current) == 0, Identity(current) == receipt.file, current.st_mode & S_IFMT == S_IFREG,
              current.st_nlink == 1, current.st_uid == geteuid(), current.st_mode & 0o077 == 0,
              current.st_size == receipt.bytes.count else { throw ProjectDiagnosticFailure.changed }
        let observed: Data?
        do { observed = try file.read(upToCount: receipt.bytes.count + 1) }
        catch { throw ProjectDiagnosticFailure.changed }
        guard observed == receipt.bytes else { throw ProjectDiagnosticFailure.changed }
        try verifyEntry(receipt.name, identity: receipt.file, in: directory)
    }
}

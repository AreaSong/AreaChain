import CoreContracts
import Foundation

public enum OrdinaryLocalLibraryError: Error, Equatable {
    case invalidLocation, missingLibrary, incompleteCreation, changedLocation, busy, unsupportedConnection
    case alreadyExists, ambiguousSelection
}

#if os(macOS)
/// 构造位置值无磁盘写入；只有显式创建可发布新库。
public struct OrdinaryLocalLibrary: Sendable {
    public let library: LibraryID
    private let anchor: URL
    private let isApplicationSupport: Bool
    private var identity: String { library.rawValue.uuidString }
    private var stageName: String { "Creating-" + identity }
    private var libraryName: String { "Library-" + identity }
    private var markerName: String { "ready-v1-" + identity }
    static let databaseName = "tasks.sqlite"
    static let resourcesName = databaseName + ".resources"
    static let sidecars = [databaseName + "-wal", databaseName + "-shm", databaseName + "-journal"]

    public static func managedCandidate(library: LibraryID) throws -> Self {
        let bundle = Bundle.main
        guard let identifier = bundle.bundleIdentifier, !identifier.isEmpty,
              identifier != "com.areachain.privacy-qa", !identifier.hasPrefix("com.areachain.privacy-qa."),
              bundle.object(forInfoDictionaryKey: "AreaChainBuildIdentitySchema") as? String == "1",
              bundle.object(forInfoDictionaryKey: "AreaChainBuildRole") as? String == "application",
              !ProcessInfo.processInfo.environment.keys.contains("XCTestConfigurationFilePath"),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              support.pathComponents.suffix(6).elementsEqual(["Library", "Containers", identifier, "Data", "Library", "Application Support"])
        else { throw OrdinaryLocalLibraryError.invalidLocation }
        return .init(library: library, anchor: support.deletingLastPathComponent(), isApplicationSupport: true)
    }

    static func synthetic(root: URL, library: LibraryID) throws -> Self {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let realTemp = URL(fileURLWithPath: try ManagedStoreFiles.canonicalSystemPath(temp), isDirectory: true)
        let components = try ManagedStoreFiles.absoluteComponents(root)
        let knownRoots = [try ManagedStoreFiles.absoluteComponents(temp), try ManagedStoreFiles.absoluteComponents(realTemp)]
        guard let systemRoot = knownRoots.first(where: { components.starts(with: $0) }),
              components.count > systemRoot.count else { throw OrdinaryLocalLibraryError.invalidLocation }
        let suffix = components.dropFirst(systemRoot.count)
        let actual = suffix.reduce(realTemp) { $0.appendingPathComponent($1, isDirectory: true) }
        return .init(library: library, anchor: actual, isApplicationSupport: false)
    }

    public func create() throws {
        let base = try managedBase(create: true)
        try base.lock(); defer { base.unlock() }
        try create(in: base)
    }

    private func create(in base: ManagedStoreFile) throws {
        if let published = try ManagedStoreFiles.childDirectory(libraryName, in: base, create: false) {
            try published.lock(); defer { published.unlock() }
            let files = try readyFiles(published)
            let admission = try OrdinaryStoreOpening.Admission(files: files, scope: .init(library: library))
            let writer = try admission.openWriter(audit: WriteAuditState())
            try writer.close()
            try base.synchronize()
            return
        }
        guard let staging = try ManagedStoreFiles.childDirectory(stageName, in: base, create: true) else {
            throw OrdinaryLocalLibraryError.incompleteCreation
        }
        try staging.lock(); defer { staging.unlock() }
        try finishStage(staging)
        try staging.verify()
        try ManagedStoreFiles.publish(stageName, as: libraryName, in: base)
        try staging.verify(base.url.appendingPathComponent(libraryName, isDirectory: true))
    }

    public func openExisting() throws -> TemporaryTaskStore {
        let base = try managedBase(create: false)
        try base.lock(); defer { base.unlock() }
        return try openExisting(in: base)
    }

    private func openExisting(in base: ManagedStoreFile) throws -> TemporaryTaskStore {
        guard let directory = try ManagedStoreFiles.childDirectory(libraryName, in: base, create: false) else {
            throw OrdinaryLocalLibraryError.missingLibrary
        }
        try directory.lock()
        let files = try readyFiles(directory)
        let scope = LibraryScope(library: library)
        let admission = try OrdinaryStoreOpening.Admission(files: files, scope: scope)
        // 若发布在 rename 之后、父目录同步之前中断，确认后先补齐这一持久边界。
        try base.synchronize()
        return try TemporaryTaskStore(storeURL: files.database.url, scope: scope, managedRoot: files.resources,
            releaseAfterClose: { directory.unlock() }) { audit in
                try admission.openWriter(audit: audit)
            }
    }

    private func finishStage(_ directory: ManagedStoreFile) throws {
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.url.path))
        let allowed = Set([Self.databaseName, Self.resourcesName, markerName] + Self.sidecars)
        guard names.isSubset(of: allowed), names.isEmpty || names.contains(Self.databaseName) else {
            throw OrdinaryLocalLibraryError.incompleteCreation
        }
        let ready = names.contains(markerName)
        if names.isEmpty { try ManagedStoreFiles.createEmptyFile(Self.databaseName, in: directory) }
        guard let database = try ManagedStoreFiles.entry(Self.databaseName, in: directory) else {
            throw OrdinaryLocalLibraryError.incompleteCreation
        }
        let mayCreateResources = !ready && names.isDisjoint(with: Self.sidecars) && database.byteCount == 0
        guard let resources = try ManagedStoreFiles.childDirectory(Self.resourcesName, in: directory, create: mayCreateResources) else {
            throw OrdinaryLocalLibraryError.incompleteCreation
        }
        guard try FileManager.default.contentsOfDirectory(atPath: resources.url.path).isEmpty else {
            throw OrdinaryLocalLibraryError.incompleteCreation
        }
        let files = OrdinaryStoreFiles(directory: directory, database: database, resources: resources,
            marker: try marker(in: directory))
        if ready {
            guard try !files.walHasFrames() else { throw OrdinaryLocalLibraryError.incompleteCreation }
            let admission = try OrdinaryStoreOpening.Admission(files: files, scope: .init(library: library))
            try admission.close()
        } else {
            try OrdinaryStoreOpening.seed(files, scope: .init(library: library))
        }
        try files.verify()
        try ManagedStoreFiles.synchronizeClosedFile(database, in: directory)
        try resources.synchronize(); try directory.synchronize()
        if !ready { try ManagedStoreFiles.createEmptyFile(markerName, in: directory) }
    }

    func readyFiles(_ directory: ManagedStoreFile) throws -> OrdinaryStoreFiles {
        guard let marker = try marker(in: directory),
              let database = try ManagedStoreFiles.entry(Self.databaseName, in: directory),
              let resources = try ManagedStoreFiles.childDirectory(Self.resourcesName, in: directory, create: false) else {
            throw OrdinaryLocalLibraryError.incompleteCreation
        }
        return .init(directory: directory, database: database, resources: resources, marker: marker)
    }

    private func marker(in directory: ManagedStoreFile) throws -> ManagedStoreEntry? {
        guard let file = try ManagedStoreFiles.entry(markerName, in: directory) else { return nil }
        guard file.byteCount == 0, file.isPrivate else { throw OrdinaryLocalLibraryError.incompleteCreation }
        return file
    }

    private func managedBase(create: Bool) throws -> ManagedStoreFile {
        var base = try ManagedStoreFiles.openRoot(anchor)
        if isApplicationSupport {
            guard let support = try ManagedStoreFiles.childDirectory("Application Support", in: base, create: create,
                requirePrivate: false) else { throw OrdinaryLocalLibraryError.missingLibrary }
            base = support
        }
        for name in ["AreaChain-Local", "Libraries"] {
            guard let next = try ManagedStoreFiles.childDirectory(name, in: base, create: create) else {
                throw OrdinaryLocalLibraryError.missingLibrary
            }
            base = next
        }
        return base
    }

    public var singleSlot: Slot { .init(origin: self) }

    /// 复用同一父目录的持久就绪/准备身份；选择与创建并用同一把锁。
    public struct Slot: Sendable {
        fileprivate let origin: OrdinaryLocalLibrary

        public func createAndOpen() throws -> (library: LibraryID, store: TemporaryTaskStore) {
            let base = try origin.managedBase(create: true)
            try base.lock(); defer { base.unlock() }
            let entry = try selection(in: base)
            guard entry?.published != true else { throw OrdinaryLocalLibraryError.alreadyExists }
            let library = location(entry?.library ?? .fresh())
            try library.create(in: base)
            return (library.library, try library.openExisting(in: base))
        }

        public func openExisting() throws -> (library: LibraryID, store: TemporaryTaskStore) {
            let base = try origin.managedBase(create: false)
            try base.lock(); defer { base.unlock() }
            guard let entry = try selection(in: base) else { throw OrdinaryLocalLibraryError.missingLibrary }
            guard entry.published else { throw OrdinaryLocalLibraryError.incompleteCreation }
            let library = location(entry.library)
            return (library.library, try library.openExisting(in: base))
        }

        private func location(_ id: LibraryID) -> OrdinaryLocalLibrary {
            .init(library: id, anchor: origin.anchor, isApplicationSupport: origin.isApplicationSupport)
        }

        private func selection(in base: ManagedStoreFile) throws -> (library: LibraryID, published: Bool)? {
            try base.verify()
            let names = try FileManager.default.contentsOfDirectory(atPath: base.url.path)
            var selected: (LibraryID, Bool)?
            for name in names {
                let prefix: String
                if name.hasPrefix("Library-") { prefix = "Library-" }
                else if name.hasPrefix("Creating-") { prefix = "Creating-" }
                else { continue }
                let value = String(name.dropFirst(prefix.count))
                guard selected == nil, let id = UUID(uuidString: value), id.uuidString == value else {
                    throw OrdinaryLocalLibraryError.ambiguousSelection
                }
                selected = (.init(rawValue: id), prefix == "Library-")
            }
            try base.verify()
            return selected
        }
    }
}

struct OrdinaryStoreFiles: Sendable {
    let directory: ManagedStoreFile
    let database: ManagedStoreEntry
    let resources: ManagedStoreFile
    let marker: ManagedStoreEntry?

    func verify() throws {
        try directory.verify(); try database.verify(in: directory); try resources.verify(); try marker?.verify(in: directory)
        for name in OrdinaryLocalLibrary.sidecars { _ = try ManagedStoreFiles.entry(name, in: directory) }
    }

    func walHasFrames() throws -> Bool {
        let wal = try ManagedStoreFiles.entry(OrdinaryLocalLibrary.databaseName + "-wal", in: directory)
        return (wal?.byteCount ?? 0) > 0
    }
}
#endif

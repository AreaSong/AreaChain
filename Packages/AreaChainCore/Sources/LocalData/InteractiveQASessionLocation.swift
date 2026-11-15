import ApplicationCore
import CoreContracts
import Foundation

/// 只由当前真实interactive QA身份推导自身容器固定根，不接受调用方根或准入开关。
public enum InteractiveQASessionLocation {
    public enum Failure: Error, Equatable { case notInteractiveQA, invalidLocation, invalidSession }
    public static func createBase() throws -> URL {
        let base = try currentBase()
        try checkDirectories(base, createMissing: true)
        return base
    }
    public static func existingBase() throws -> URL {
        let base = try currentBase()
        try checkDirectories(base, createMissing: false)
        return base
    }
    public static func sessionRoot(sessionID: UUID) throws -> URL {
        try existingBase().appendingPathComponent("AreaChain-QA-" + sessionID.uuidString, isDirectory: true)
    }
    public static func marker(sessionID: UUID, libraryID: UUID) throws -> InteractiveQASessionMarker {
        let identifier = try verifiedIdentifier(), root = try sessionRoot(sessionID: sessionID)
        try checkDirectories(root, createMissing: false)
        return .init(schema: 1, bundleIdentifier: identifier, sessionID: sessionID, libraryID: libraryID, rootPath: root.path)
    }
    public static func loadSession(root: URL) throws -> InteractiveQASessionMarker {
        let identifier = try verifiedIdentifier(), base = try existingBase()
        try canonical(root)
        guard root.deletingLastPathComponent().path == base.path,
              root.lastPathComponent.hasPrefix("AreaChain-QA-"),
              let id = UUID(uuidString: String(root.lastPathComponent.dropFirst("AreaChain-QA-".count))),
              root.lastPathComponent == "AreaChain-QA-" + id.uuidString else { throw Failure.invalidSession }
        try checkDirectories(root, createMissing: false)
        return try checkedMarker(root.appendingPathComponent("session.json"), root: root, identifier: identifier, sessionID: id)
    }
    public static func storeURL(root: URL, filename: String, library: LibraryID) throws -> URL {
        guard filename == "tasks.sqlite" else { throw Failure.invalidLocation }
        let marker = try loadSession(root: root)
        guard marker.libraryID == library.rawValue else { throw Failure.invalidSession }
        let file = root.appendingPathComponent(filename)
        try canonical(file)
        if let attributes = try attributesIfPresent(file.path) {
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else { throw Failure.invalidLocation }
        }
        return file
    }
    private static func currentBase() throws -> URL {
        let identifier = try verifiedIdentifier()
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw Failure.invalidLocation
        }
        return try fixedBase(applicationSupport: support, identifier: identifier)
    }
    private static func verifiedIdentifier() throws -> String {
        let bundle = Bundle.main
        guard let identifier = bundle.bundleIdentifier,
              identifier.hasPrefix("com.areachain.privacy-qa."), identifier.hasSuffix(".interactive"),
              bundle.object(forInfoDictionaryKey: "AreaChainBuildIdentitySchema") as? String == "1",
              bundle.object(forInfoDictionaryKey: "AreaChainBuildRole") as? String == "qa",
              bundle.object(forInfoDictionaryKey: "AreaChainQABundleIdentifier") as? String == identifier,
              bundle.object(forInfoDictionaryKey: "AreaChainQAExecutionMode") as? String == "interactive" else { throw Failure.notInteractiveQA }
        return identifier
    }
    // 以下路径原语不给Store签发位置资格；测试可用合成目录验证，实际准入始终从currentBase取系统根。
    static func fixedBase(applicationSupport: URL, identifier: String) throws -> URL {
        try canonical(applicationSupport)
        let suffix = ["Library", "Containers", identifier, "Data", "Library", "Application Support"]
        guard applicationSupport.pathComponents.suffix(suffix.count).elementsEqual(suffix) else { throw Failure.invalidLocation }
        return applicationSupport.appendingPathComponent("AreaChain-QA", isDirectory: true).appendingPathComponent("Sessions", isDirectory: true)
    }
    static func checkDirectories(_ url: URL, createMissing: Bool) throws {
        try canonical(url)
        var path = ""
        for component in url.pathComponents.dropFirst() {
            path += "/" + component
            if try attributesIfPresent(path) == nil {
                guard createMissing else { throw Failure.invalidLocation }
                do {
                    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false,
                        attributes: [.posixPermissions: NSNumber(value: 0o700)])
                } catch {
                    // 另一合法调用可同时创建固定ancestor；仍需重新核类型和链接。
                    guard try attributesIfPresent(path) != nil else { throw error }
                }
            }
            guard let attributes = try attributesIfPresent(path), attributes[.type] as? FileAttributeType == .typeDirectory,
                  URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path else { throw Failure.invalidLocation }
        }
    }
    static func checkedMarker(_ file: URL, root: URL, identifier: String, sessionID: UUID) throws -> InteractiveQASessionMarker {
        try canonical(file)
        guard file.path == root.appendingPathComponent("session.json").path, let attributes = try attributesIfPresent(file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue == 1,
              let size = (attributes[.size] as? NSNumber)?.intValue, (0...4096).contains(size) else { throw Failure.invalidSession }
        let data = try Data(contentsOf: file)
        guard data.count <= 4096 else { throw Failure.invalidSession }
        let marker = try JSONDecoder().decode(InteractiveQASessionMarker.self, from: data)
        guard marker.schema == 1, marker.bundleIdentifier == identifier, marker.sessionID == sessionID,
              marker.rootPath == root.path else { throw Failure.invalidSession }
        return marker
    }
    private static func canonical(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), url.path == url.standardizedFileURL.path,
              url.resolvingSymlinksInPath().path == url.path else { throw Failure.invalidLocation }
    }
    private static func attributesIfPresent(_ path: String) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: path) }
        catch {
            let error = error as NSError
            guard error.domain == NSCocoaErrorDomain, [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) else { throw error }
            return nil
        }
    }
}

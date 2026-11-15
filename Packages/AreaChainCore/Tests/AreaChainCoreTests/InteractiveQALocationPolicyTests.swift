import ApplicationCore
import CoreContracts
import Foundation
@testable import LocalData
import XCTest

final class InteractiveQALocationPolicyTests: XCTestCase {
    private let identifier = "com.areachain.privacy-qa.interactive"
    func testMissingSupportAndBothFixedChildrenAreCreatedInOrderUsingCanonicalPaths() throws {
        let fixture = try QALocationFixture(), support = support(in: fixture)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
        let base = try InteractiveQASessionLocation.fixedBase(applicationSupport: support, identifier: identifier)
        try createAndTrace(base)
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.path))
        XCTAssertEqual(base.path, support.appendingPathComponent("AreaChain-QA").appendingPathComponent("Sessions").path)
        try InteractiveQASessionLocation.checkDirectories(URL(fileURLWithPath: base.path, isDirectory: false), createMissing: false)
        for directory in [support, support.appendingPathComponent("AreaChain-QA"), base] {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeDirectory)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        }
    }
    func testLinksAtSupportOrEitherFixedChildAreRejectedEvenWhenTheyResolveInsideTheFixture() throws {
        for part in ["Application Support", "AreaChain-QA", "Sessions"] {
            let fixture = try QALocationFixture(), support = support(in: fixture)
            let base = try InteractiveQASessionLocation.fixedBase(applicationSupport: support, identifier: identifier)
            let link = part == "Application Support" ? support : part == "AreaChain-QA" ? support.appendingPathComponent(part) : base
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            let target = fixture.root.appendingPathComponent("own-link-target", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            XCTAssertThrowsError(try createAndTrace(base))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
        }
    }
    func testMarkerIsOneRegularSmallFileBoundToExactIdentitySessionAndCanonicalRoot() throws {
        let fixture = try QALocationFixture(), support = support(in: fixture)
        let base = try InteractiveQASessionLocation.fixedBase(applicationSupport: support, identifier: identifier)
        try InteractiveQASessionLocation.checkDirectories(base, createMissing: true)
        let session = UUID(), root = base.appendingPathComponent("AreaChain-QA-" + session.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let marker = InteractiveQASessionMarker(schema: 1, bundleIdentifier: identifier, sessionID: session, libraryID: UUID(), rootPath: root.path)
        let file = root.appendingPathComponent("session.json")
        try JSONEncoder().encode(marker).write(to: file, options: .withoutOverwriting)
        XCTAssertEqual(try InteractiveQASessionLocation.checkedMarker(file, root: root, identifier: identifier, sessionID: session), marker)
        XCTAssertThrowsError(try InteractiveQASessionLocation.checkedMarker(file, root: root, identifier: identifier + ".wrong", sessionID: session))
        XCTAssertThrowsError(try InteractiveQASessionLocation.checkedMarker(file, root: root, identifier: identifier, sessionID: UUID()))
        try FileManager.default.removeItem(at: file)
        let target = root.appendingPathComponent("other.json"); try JSONEncoder().encode(marker).write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try InteractiveQASessionLocation.checkedMarker(file, root: root, identifier: identifier, sessionID: session))
        try FileManager.default.removeItem(at: file); try Data(repeating: 32, count: 4097).write(to: file)
        XCTAssertThrowsError(try InteractiveQASessionLocation.checkedMarker(file, root: root, identifier: identifier, sessionID: session))
    }
    func testOrdinaryTestProcessCannotTurnThePathUtilitiesIntoSupportStoreAuthority() throws {
        XCTAssertThrowsError(try InteractiveQASessionLocation.createBase()) {
            XCTAssertEqual($0 as? InteractiveQASessionLocation.Failure, .notInteractiveQA)
        }
        XCTAssertThrowsError(try InteractiveQASessionLocation.existingBase())
        let fixture = try QALocationFixture(), root = fixture.root.resolvingSymlinksInPath()
        XCTAssertThrowsError(try InteractiveQASessionLocation.storeURL(root: root, filename: "tasks.sqlite", library: DomainExamples.scope.library))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.url.path))
        XCTAssertThrowsError(try InteractiveQASessionLocation.fixedBase(applicationSupport: root, identifier: identifier))
    }
    private func createAndTrace(_ base: URL) throws {
        do { try InteractiveQASessionLocation.checkDirectories(base, createMissing: true) }
        catch {
            var path = ""
            for component in base.pathComponents.dropFirst() {
                path += "/" + component
                let attributes = try? FileManager.default.attributesOfItem(atPath: path)
                print("qa-path-diagnostic component=\(component) type=\(String(describing: attributes?[.type])) " +
                    "actual=\(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) expected=\(path)")
            }
            throw error
        }
    }
    private func support(in fixture: QALocationFixture) -> URL {
        fixture.root.resolvingSymlinksInPath().appendingPathComponent("Library").appendingPathComponent("Containers")
            .appendingPathComponent(identifier).appendingPathComponent("Data").appendingPathComponent("Library")
            .appendingPathComponent("Application Support", isDirectory: true)
    }
}

/// Foundation的系统tmp路径含/var链接；此处验证的是无链接的固定根路径原语。
private final class QALocationFixture {
    let root: URL
    var url: URL { root.appendingPathComponent("tasks.sqlite") }
    init() throws {
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        root = repository.appendingPathComponent("build", isDirectory: true).appendingPathComponent("qa-location-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
}

import ApplicationCore
import CoreContracts
import Foundation
import GRDB
import LocalData
import XCTest

final class TaskStoreLocationTests: XCTestCase {
    func testTraversalAndRootOutsideTemporaryDirectoryAreRejectedBeforeWriting() throws {
        let fixture = try TaskStoreExamples()
        for filename in ["../escape.sqlite", ".", "..", ""] {
            XCTAssertThrowsError(try TemporaryTaskStore(temporaryRoot: fixture.root, filename: filename, scope: DomainExamples.scope)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .invalidLocation)
            }
        }
        XCTAssertThrowsError(try TemporaryTaskStore(temporaryRoot: URL(fileURLWithPath: "/"), scope: DomainExamples.scope)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidLocation)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.url.path))
    }

    func testSymbolicRootAndDatabaseFileCannotEscapeOwnedTemporaryRoot() throws {
        let fixture = try TaskStoreExamples()
        let elsewhere = try TaskStoreExamples()
        let sentinel = elsewhere.root.appendingPathComponent("sentinel.sqlite")
        let bytes = Data("unchanged synthetic file".utf8)
        try bytes.write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: fixture.url, withDestinationURL: sentinel)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .invalidLocation) }
        XCTAssertEqual(try Data(contentsOf: sentinel), bytes)
        let link = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/"))
        XCTAssertThrowsError(try TemporaryTaskStore(temporaryRoot: link, scope: DomainExamples.scope)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .invalidLocation)
        }
    }

    func testExistingDifferentLibraryCannotBeReboundOrOverwritten() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let original = try fixture.seed(store)
        try store.close()
        let before = try Data(contentsOf: fixture.url)
        XCTAssertThrowsError(try TemporaryTaskStore(temporaryRoot: fixture.root,
            scope: .init(library: ContractExamples.otherLibrary))) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        XCTAssertEqual(try Data(contentsOf: fixture.url), before)
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(original.reference), original)
    }

    func testUnknownSchemaAndVersionAreRejectedWithoutRebuilding() throws {
        for setup in ["CREATE TABLE unrelated(value TEXT); INSERT INTO unrelated VALUES ('keep')", "PRAGMA user_version=99"] {
            let fixture = try TaskStoreExamples()
            try fixture.sql(setup)
            let before = try Data(contentsOf: fixture.url)
            XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
            XCTAssertEqual(try Data(contentsOf: fixture.url), before)
        }
    }
}

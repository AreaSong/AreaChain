#if os(macOS)
import ApplicationCore
import CoreContracts
import Darwin
import Domain
import Foundation
import GRDB
@testable import LocalData
import SQLite3
import XCTest

final class OrdinaryLocalLibraryTests: XCTestCase {
    func testSingleSlotFiniteSelectionNeverCreatesOnOpenOrGuessesBetweenPublishedLibraries() throws {
        let f = try OrdinaryLibraryFixture()
        let single = f.library.singleSlot
        XCTAssertThrowsError(try single.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .missingLibrary) }
        XCTAssertEqual(try f.names(f.root), [])
        let opened = try single.createAndOpen()
        try opened.store.close()
        XCTAssertThrowsError(try single.createAndOpen()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .alreadyExists) }
        let reopened = try single.openExisting()
        XCTAssertEqual(reopened.library, opened.library)
        try reopened.store.close()
        try OrdinaryLocalLibrary.synthetic(root: f.root, library: .fresh()).create()
        let before = try f.names(f.base)
        XCTAssertEqual(before.count, 2)
        XCTAssertThrowsError(try single.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .ambiguousSelection) }
        XCTAssertThrowsError(try single.createAndOpen()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .ambiguousSelection) }
        XCTAssertEqual(try f.names(f.base), before)
    }

    func testSingleSlotCreateResumesTheOnlyStagedIdentityAndOpenLeavesItUntouched() throws {
        let f = try OrdinaryLibraryFixture()
        try f.directory(f.stage)
        let slot = f.library.singleSlot
        XCTAssertThrowsError(try slot.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .incompleteCreation) }
        XCTAssertEqual(try f.names(f.stage), [])
        let opened = try slot.createAndOpen()
        defer { try? opened.store.close() }
        XCTAssertEqual(opened.library, f.library.library)
        XCTAssertEqual(try f.names(f.base), [f.ready.lastPathComponent])
    }

    func testOnlyCreatePublishesAndBothTaskAndResourceSurviveReopen() throws {
        let f = try OrdinaryLibraryFixture()
        XCTAssertThrowsError(try f.library.openExisting())
        XCTAssertEqual(try f.names(f.root), [])
        try f.library.create()
        XCTAssertEqual(try f.names(f.base), [f.ready.lastPathComponent])
        let publishing = try ManagedStoreFiles.openRoot(f.base)
        try publishing.lock()
        XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .busy) }
        publishing.unlock()
        let store = try f.library.openExisting()
        defer { try? store.close() }
        let occurrence = try f.seed(store)
        let bytes = Data("Synthetic ordinary bytes".utf8)
        let (request, resource) = try ResourceExamples.stage(store, index: 9701, bytes: bytes)
        guard case .committed = try store.commitResource(request) else { return XCTFail("资源没有提交") }
        XCTAssertEqual(try store.readConnectionSettings(),
            .init(busyMilliseconds: 200, journal: "wal", synchronous: 2, foreignKeys: true))
        XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .busy) }
        XCTAssertThrowsError(try f.library.create()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .busy) }
        try store.close()
        try f.library.create()
        let reopened = try f.library.openExisting()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(occurrence.reference), occurrence)
        XCTAssertEqual(try reopened.openResource(.fixed(resource.content.reference)).bytes, bytes)
        XCTAssertEqual(try f.names(f.base), [f.ready.lastPathComponent])
    }

    func testSameIdentityResumesIncompleteStageAndAlreadyPreparedStage() throws {
        for stageReady in [false, true] {
            let f = try OrdinaryLibraryFixture()
            if stageReady {
                try f.library.create()
                try FileManager.default.moveItem(at: f.ready, to: f.stage)
            } else {
                try f.directory(f.stage)
                try Data().write(to: f.stage.appendingPathComponent(OrdinaryLocalLibrary.databaseName), options: .withoutOverwriting)
            }
            let before = try f.names(f.stage)
            XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .missingLibrary) }
            XCTAssertEqual(try f.names(f.stage), before)
            try f.library.create()
            XCTAssertEqual(try f.names(f.base), [f.ready.lastPathComponent])
            let store = try f.library.openExisting(); defer { try? store.close() }
            XCTAssertNil(try store.readOccurrence(DomainExamples.occurrence().reference))
        }
    }

    func testUnknownStageAndOldStagedDatabaseAreRejectedWithoutReplacingFiles() throws {
        for unknownEntry in [true, false] {
            let f = try OrdinaryLibraryFixture()
            try f.directory(f.stage)
            if unknownEntry {
                try Data([1, 9]).write(to: f.stage.appendingPathComponent("unknown"))
            } else {
                try f.directory(f.stage.appendingPathComponent(OrdinaryLocalLibrary.resourcesName))
                try f.writeOldFormat(f.stage.appendingPathComponent(OrdinaryLocalLibrary.databaseName))
            }
            let names = try f.names(f.stage)
            let firstFile = f.stage.appendingPathComponent(unknownEntry ? "unknown" : OrdinaryLocalLibrary.databaseName)
            let bytes = try Data(contentsOf: firstFile)
            XCTAssertThrowsError(try f.library.create())
            XCTAssertEqual(try f.names(f.stage), names)
            XCTAssertEqual(try Data(contentsOf: firstFile), bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.ready.path))
        }
    }

    func testPublishedDirectoryWithMissingDatabaseResourcesOrMarkerNeverGetsRepaired() throws {
        for component in [OrdinaryLocalLibrary.databaseName, OrdinaryLocalLibrary.resourcesName, OrdinaryLibraryFixture.marker] {
            let f = try OrdinaryLibraryFixture()
            try f.library.create()
            let original = f.ready.appendingPathComponent(component), parked = f.root.appendingPathComponent("removed")
            try FileManager.default.moveItem(at: original, to: parked)
            let before = try f.names(f.ready)
            XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .incompleteCreation) }
            XCTAssertThrowsError(try f.library.create()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .incompleteCreation) }
            XCTAssertEqual(try f.names(f.ready), before)
            XCTAssertTrue(FileManager.default.fileExists(atPath: parked.path))
        }
    }

    func testPreparedStageContainingAnUnknownResourceIsPreservedAndNotPublished() throws {
        let f = try OrdinaryLibraryFixture()
        try f.library.create()
        try FileManager.default.moveItem(at: f.ready, to: f.stage)
        let foreign = f.stage.appendingPathComponent(OrdinaryLocalLibrary.resourcesName).appendingPathComponent("unknown")
        let bytes = Data("Not from library creation".utf8)
        try bytes.write(to: foreign, options: .withoutOverwriting)
        XCTAssertThrowsError(try f.library.create()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .incompleteCreation) }
        XCTAssertEqual(try Data(contentsOf: foreign), bytes)
        XCTAssertEqual(try f.names(f.base), [f.stage.lastPathComponent])
    }

    func testClosedOldWALWrongLibraryAndEmptyMainFailWithoutSidecarCreation() throws {
        for mode in ["old", "foreign", "empty"] {
            let f = try OrdinaryLibraryFixture()
            try f.library.create()
            try FileManager.default.moveItem(at: f.database, to: f.root.appendingPathComponent("original"))
            if mode == "old" {
                try f.writeOldFormat(f.database)
            } else if mode == "foreign" {
                let other = LibraryScope(library: .fresh())
                let writer = try TemporaryTaskStore(temporaryRoot: f.ready, scope: other)
                try writer.close()
            } else {
                try Data().write(to: f.database, options: .withoutOverwriting)
            }
            try f.removeClosedSidecars()
            let before = try f.names(f.ready), bytes = try Data(contentsOf: f.database)
            XCTAssertTrue(Set(before).isDisjoint(with: OrdinaryLocalLibrary.sidecars))
            XCTAssertThrowsError(try f.library.openExisting()) {
                XCTAssertEqual($0 as? TaskPersistenceError, mode == "foreign" ? .wrongLibrary : .unsupportedStore)
            }
            XCTAssertThrowsError(try f.library.create())
            XCTAssertEqual(try f.names(f.ready), before)
            XCTAssertEqual(try Data(contentsOf: f.database), bytes)
        }
    }

    func testDatabaseDisappearanceOrReplacementAfterReadOnlyAdmissionNeverOpensAnotherFile() throws {
        for replaced in [false, true] {
            let f = try OrdinaryLibraryFixture()
            try f.library.create()
            let directory = try ManagedStoreFiles.openRoot(f.ready)
            try directory.lock()
            let files = try f.library.readyFiles(directory)
            let preflight = try OrdinaryStoreOpening.Admission(files: files, scope: DomainExamples.scope)
            let parked = f.root.appendingPathComponent("parked")
            try FileManager.default.moveItem(at: f.database, to: parked)
            if replaced { try FileManager.default.copyItem(at: parked, to: f.database) }
            let before = try f.names(f.ready), original = try Data(contentsOf: parked)
            XCTAssertThrowsError(try preflight.openWriter(audit: WriteAuditState())) {
                XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .changedLocation)
            }
            XCTAssertEqual(try f.names(f.ready), before)
            XCTAssertEqual(try Data(contentsOf: parked), original)
            if replaced { XCTAssertEqual(try Data(contentsOf: f.database), original) }
        }
    }

    func testDamagedCurrentTaskAndOccurrencePayloadsRefuseCleanPublishedLibrary() throws {
        for table in ["tasks", "occurrences"] {
            let f = try OrdinaryLibraryFixture()
            try f.library.create()
            let store = try f.library.openExisting()
            _ = try f.seed(store)
            try store.close()
            let writer = try DatabaseQueue(path: f.database.path)
            try writer.write { try $0.execute(sql: "UPDATE \(table) SET payload = X'00'") }
            _ = try writer.writeWithoutTransaction { try $0.checkpoint(.truncate) }
            try writer.close()
            try f.removeClosedSidecars()
            let before = try f.names(f.ready), bytes = try Data(contentsOf: f.database)
            XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertThrowsError(try f.library.create()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertEqual(try f.names(f.ready), before)
            XCTAssertEqual(try Data(contentsOf: f.database), bytes)
        }
    }

    func testHardLinkedDatabaseAndDanglingSidecarsAreRejectedWithoutOpeningThem() throws {
        let f = try OrdinaryLibraryFixture()
        try f.library.create()
        let secondName = f.root.appendingPathComponent("external-hardlink")
        try FileManager.default.linkItem(at: f.database, to: secondName)
        XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .invalidLocation) }
        try FileManager.default.removeItem(at: secondName)
        for name in OrdinaryLocalLibrary.sidecars {
            try f.removeClosedSidecars()
            let sidecar = f.ready.appendingPathComponent(name)
            let absent = f.root.appendingPathComponent("external-missing")
            try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: absent)
            let before = try f.names(f.ready)
            XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .invalidLocation) }
            XCTAssertEqual(try f.names(f.ready), before)
            XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
            try FileManager.default.removeItem(at: sidecar)
        }
    }

    func testCloseBusyKeepsDirectoryLeaseUntilSQLiteActuallyCloses() throws {
        let f = try OrdinaryLibraryFixture()
        try f.library.create()
        let store = try f.library.openExisting()
        let statement = try store.queue.writeWithoutTransaction { db -> OpaquePointer in
            var raw: OpaquePointer?
            guard sqlite3_prepare_v2(db.sqliteConnection, "SELECT 1", -1, &raw, nil) == SQLITE_OK,
                  let raw else { throw TaskPersistenceError.unavailable }
            return raw
        }
        XCTAssertThrowsError(try store.close()) { XCTAssertEqual($0 as? TaskPersistenceError, .busy) }
        XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .busy) }
        sqlite3_finalize(statement)
        try store.close()
        let reopened = try f.library.openExisting()
        try reopened.close()
    }

    func testActualWriterCannotFallbackToReadOnlyWhenModeIsRW() throws {
        let f = try OrdinaryLibraryFixture()
        try f.library.create()
        try f.removeClosedSidecars()
        XCTAssertEqual(chmod(f.database.path, 0o400), 0)
        let before = try f.names(f.ready), bytes = try Data(contentsOf: f.database)
        XCTAssertThrowsError(try f.library.openExisting()) {
            if let error = $0 as? DatabaseError {
                XCTAssertTrue([.SQLITE_READONLY, .SQLITE_CANTOPEN].contains(error.resultCode))
            } else {
                XCTAssertEqual($0 as? OrdinaryLocalLibraryError, .unsupportedConnection)
            }
        }
        XCTAssertEqual(try f.names(f.ready), before)
        XCTAssertEqual(try Data(contentsOf: f.database), bytes)
        XCTAssertEqual(chmod(f.database.path, 0o600), 0)
        let writable = try f.library.openExisting()
        try writable.close()
    }

    func testDirtyWALWithDamagedCurrentPayloadRefusesWriterAdmission() throws {
        let f = try OrdinaryLibraryFixture()
        try f.library.create()
        let store = try f.library.openExisting()
        _ = try f.seed(store)
        try store.close()
        let writer = try DatabaseQueue(path: f.database.path)
        defer { try? writer.close() }
        try writer.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_autocheckpoint=0") }
        try writer.write { try $0.execute(sql: "UPDATE occurrences SET payload = X'00'") }
        let wal = f.ready.appendingPathComponent(OrdinaryLocalLibrary.databaseName + "-wal")
        XCTAssertGreaterThan(try Data(contentsOf: wal).count, 32)
        XCTAssertThrowsError(try f.library.openExisting()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try writer.read { try Data.fetchOne($0, sql: "SELECT payload FROM occurrences") }, Data([0]))
    }

    func testColdReopenReadsCommittedNonemptyWALFromKilledSyntheticWriter() throws {
        let f = try OrdinaryLibraryFixture()
        try f.library.create()
        let original = try f.library.openExisting()
        let occurrence = try f.seed(original)
        try original.close()
        let child = try TaskStoreProcessFixture(request: .init(root: f.ready, original: occurrence, mode: "commitAndWait"))
        defer { child.cleanup() }
        XCTAssertEqual(try child.event("ready").pid, child.process.processIdentifier)
        try child.send("go")
        XCTAssertEqual(try child.event("committed").state, "completed")
        try child.send("crash")
        XCTAssertTrue(child.waitForExit())
        XCTAssertEqual(child.process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.process.terminationStatus, SIGKILL)
        let wal = f.ready.appendingPathComponent(OrdinaryLocalLibrary.databaseName + "-wal")
        XCTAssertGreaterThan(try Data(contentsOf: wal).count, 32)
        let reopened = try f.library.openExisting(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(occurrence.reference)?.revision, DomainExamples.changedRevision)
        XCTAssertEqual(try reopened.readOccurrence(occurrence.reference)?.facts.map(\.command), [.complete])
    }
}

private final class OrdinaryLibraryFixture {
    static let marker = "ready-v1-" + DomainExamples.scope.library.rawValue.uuidString
    let root: URL
    let library: OrdinaryLocalLibrary
    var base: URL { root.appendingPathComponent("AreaChain-Local/Libraries", isDirectory: true) }
    var ready: URL { base.appendingPathComponent("Library-" + library.library.rawValue.uuidString, isDirectory: true) }
    var stage: URL { base.appendingPathComponent("Creating-" + library.library.rawValue.uuidString, isDirectory: true) }
    var database: URL { ready.appendingPathComponent(OrdinaryLocalLibrary.databaseName) }

    init() throws {
        let tempPath = try ManagedStoreFiles.canonicalSystemPath(FileManager.default.temporaryDirectory)
        let temp = URL(fileURLWithPath: tempPath, isDirectory: true)
        root = temp.appendingPathComponent("AreaChain ordinary ? %# 中文 " + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        library = try .synthetic(root: root, library: DomainExamples.scope.library)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func names(_ directory: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() }
    func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    func removeClosedSidecars() throws {
        for name in try names(ready) where OrdinaryLocalLibrary.sidecars.contains(name) {
            try FileManager.default.removeItem(at: ready.appendingPathComponent(name))
        }
    }
    func seed(_ store: TemporaryTaskStore) throws -> TaskOccurrence {
        let occurrence = try DomainExamples.occurrence(allowsSkipping: true)
        try store.createTask(DomainExamples.definition(allowsSkipping: true), occurrence: occurrence)
        return occurrence
    }
    func writeOldFormat(_ file: URL) throws {
        var configuration = Configuration(); configuration.journalMode = .wal
        let writer = try DatabaseQueue(path: file.path, configuration: configuration)
        defer { try? writer.close() }
        try writer.write { db in
            for sql in LegacyCollectionSchema.version12 { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=12")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,12)", arguments: [library.library.rawValue.uuidString])
        }
        _ = try writer.writeWithoutTransaction { try $0.checkpoint(.truncate) }
        try writer.close()
    }
}
#endif

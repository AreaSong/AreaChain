#if os(macOS)
import Darwin
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class TaskStoreProcessTests: XCTestCase {
    private func seed(_ fixture: TaskStoreExamples) throws -> TaskOccurrence {
        let store = try fixture.open()
        defer { try? store.close() }
        return try fixture.seed(store)
    }

    private func ready(_ process: TaskStoreProcessFixture) throws {
        let runtime = try process.event("runtime")
        XCTAssertFalse(try XCTUnwrap(runtime.sqliteVersion).isEmpty)
        XCTAssertFalse(try XCTUnwrap(runtime.sourceID).isEmpty)
        XCTAssertFalse(try XCTUnwrap(runtime.compileOptions).isEmpty)
        let host = try DatabaseQueue()
        defer { try? host.close() }
        try host.read { db in
            let version = try String.fetchOne(db, sql: "SELECT sqlite_version()")
            let sourceID = try String.fetchOne(db, sql: "SELECT sqlite_source_id()")
            let options = try String.fetchAll(db, sql: "PRAGMA compile_options")
            XCTAssertEqual(runtime.sqliteVersion, version)
            XCTAssertEqual(runtime.sourceID, sourceID)
            XCTAssertEqual(runtime.compileOptions?.sorted(), options.sorted())
            let diagnostic = "Host test SQLite runtime=\(version ?? "missing") source_id=\(sourceID ?? "missing") compile_options=\(options.sorted())\n"
            try FileHandle.standardError.write(contentsOf: Data(diagnostic.utf8))
        }
        let diagnostic = "Process probe SQLite runtime=\(runtime.sqliteVersion ?? "missing") source_id=\(runtime.sourceID ?? "missing") compile_options=\(runtime.compileOptions ?? [])\n"
        try FileHandle.standardError.write(contentsOf: Data(diagnostic.utf8))
        XCTAssertEqual(try process.event("ready").pid, process.process.processIdentifier)
    }

    private func checkIntegrity(_ fixture: TaskStoreExamples) throws {
        let db = try DatabaseQueue(path: fixture.url.path)
        defer { try? db.close() }
        try db.read {
            XCTAssertEqual(try String.fetchAll($0, sql: "PRAGMA integrity_check"), ["ok"])
            XCTAssertEqual(try Row.fetchAll($0, sql: "PRAGMA foreign_key_check").count, 0)
        }
    }

    func testTwoIndependentProcessesCASHasExactlyOneWinnerAndOneStaleRevision() throws {
        let fixture = try TaskStoreExamples()
        let original = try seed(fixture)
        let first = try TaskStoreProcessFixture(request: .init(root: fixture.root, original: original, mode: "cas"))
        defer { first.cleanup() }
        try ready(first)
        let second = try TaskStoreProcessFixture(request: .init(root: fixture.root, original: original, mode: "cas", command: "cancel"))
        defer { second.cleanup() }
        try ready(second)
        XCTAssertNotEqual(first.process.processIdentifier, second.process.processIdentifier)
        try first.send("go"); try second.send("go")
        XCTAssertTrue(first.waitForExit()); XCTAssertTrue(second.waitForExit())
        let store = try fixture.open()
        defer { try? store.close() }
        let saved = try XCTUnwrap(store.readOccurrence(original.reference))
        let winner = saved.state == .completed ? first : second
        let loser = saved.state == .completed ? second : first
        XCTAssertEqual(try winner.event("committed").revision, DomainExamples.changedRevision.rawValue.uuidString)
        XCTAssertEqual(try loser.event("rejected").category, "staleRevision")
        XCTAssertTrue([OccurrenceState.completed, .cancelled].contains(saved.state))
        XCTAssertEqual(saved.facts.map(\.command), saved.state == .completed ? [.complete] : [.cancel])
        XCTAssertEqual(saved.facts[0].time.recordedAt, try DomainExamples.instant(500))
        XCTAssertEqual(saved.revision, DomainExamples.changedRevision)
        try checkIntegrity(fixture)
    }

    func testSeparateProcessHoldingTransactionMakesPreparedWriterReportBusy() throws {
        let fixture = try TaskStoreExamples()
        let original = try seed(fixture)
        let writer = try TaskStoreProcessFixture(request: .init(root: fixture.root, original: original, mode: "cas", busyMilliseconds: 20))
        defer { writer.cleanup() }
        // 本场景固定已开连接后的写锁竞争；连接创建本身的协调是单独的生产候选门槛。
        try ready(writer)
        let holder = try TaskStoreProcessFixture(request: .init(root: fixture.root, original: original, mode: "holdTransaction"))
        defer { holder.cleanup() }
        try ready(holder)
        try holder.send("go")
        XCTAssertEqual(try holder.event("transactionReady").revision, original.revision.rawValue.uuidString)
        try writer.send("go")
        XCTAssertEqual(try writer.event("rejected").category, "busy")
        XCTAssertTrue(writer.waitForExit())
        try holder.send("release")
        XCTAssertTrue(holder.waitForExit())
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(original.reference), original)
        try checkIntegrity(fixture)
    }

    func testSIGKILLAfterAcknowledgedCommitKeepsDirectSnapshotAndFacts() throws {
        let fixture = try TaskStoreExamples()
        let original = try seed(fixture)
        let child = try TaskStoreProcessFixture(request: .init(root: fixture.root, original: original, mode: "commitAndWait"))
        defer { child.cleanup() }
        try ready(child)
        try child.send("go")
        let receipt = try child.event("committed")
        XCTAssertEqual(receipt.state, "completed")
        XCTAssertEqual(receipt.facts, 1)
        try child.send("crash")
        XCTAssertTrue(child.waitForExit())
        XCTAssertEqual(child.process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.process.terminationStatus, SIGKILL)
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        let saved = try XCTUnwrap(reopened.readOccurrence(original.reference))
        XCTAssertEqual(saved.state, .completed)
        XCTAssertEqual(saved.reference, original.reference)
        XCTAssertEqual(saved.revision, DomainExamples.changedRevision)
        XCTAssertEqual(saved.facts.map(\.command), [.complete])
        XCTAssertEqual(saved.facts[0].time.recordedAt, try DomainExamples.instant(500))
        try checkIntegrity(fixture)
    }

    func testSIGKILLInsideUncommittedSQLTransactionKeepsOriginalSnapshot() throws {
        let fixture = try TaskStoreExamples()
        let original = try seed(fixture)
        let observer = try fixture.open()
        let child = try TaskStoreProcessFixture(request: .init(root: fixture.root, original: original, mode: "uncommittedAndWait"))
        defer { child.cleanup(); try? observer.close() }
        try ready(child)
        try child.send("go")
        XCTAssertEqual(try child.event("transactionReady").revision, DomainExamples.changedRevision.rawValue.uuidString)
        XCTAssertEqual(try observer.readOccurrence(original.reference), original)
        try child.send("crash")
        XCTAssertTrue(child.waitForExit())
        XCTAssertEqual(child.process.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.process.terminationStatus, SIGKILL)
        try observer.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(original.reference), original)
        try checkIntegrity(fixture)
    }
}
#endif

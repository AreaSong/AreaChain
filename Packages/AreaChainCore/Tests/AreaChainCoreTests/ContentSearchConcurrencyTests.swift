import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ContentSearchConcurrencyTests: XCTestCase {
    private final class ReadBarrier: @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var armed = true
        private var expired = false
        private var value: Result<ContentSearchSnapshot, Error>?
        func pauseOnce() {
            lock.lock(); let pause = armed; armed = false; lock.unlock()
            guard pause else { return }
            entered.signal()
            if resume.wait(timeout: .now() + 10) != .success { lock.lock(); expired = true; lock.unlock() }
        }
        func finish(_ result: Result<ContentSearchSnapshot, Error>) {
            lock.lock(); value = result; lock.unlock(); done.signal()
        }
        func result() throws -> ContentSearchSnapshot {
            lock.lock(); defer { lock.unlock() }
            XCTAssertFalse(expired)
            return try XCTUnwrap(value).get()
        }
    }

    func testReadAndLaterPagesKeepOneSnapshotWhileAnotherConnectionChangesBothKinds() throws {
        let fixture = try TaskStoreExamples(), reader = try fixture.open(), writer = try fixture.open()
        defer { try? reader.close(); try? writer.close() }
        let task = try ContentSearchExamples.task(writer)
        let record = try ContentSearchExamples.record(writer)
        let barrier = ReadBarrier()
        // 借用仍永久失格；仅暂停固定SQL，不给产品暴露任意数据库回调。
        reader.queue.writeWithoutTransaction { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT o.library,o.object,o.kind FROM objects o LEFT JOIN collections c") { barrier.pauseOnce() }
            }
        }
        DispatchQueue.global().async { barrier.finish(Result { try ContentSearchExamples.search(reader) }) }
        var finished = false
        defer { barrier.resume.signal(); if !finished { _ = barrier.done.wait(timeout: .now() + 10) } }
        XCTAssertEqual(barrier.entered.wait(timeout: .now() + 10), .success)
        _ = try writer.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(task, title: "changed", body: "changed")))
        _ = try writer.commitRecord(RecordPersistenceExamples.operation(.edit(RecordPersistenceExamples.edit(record,
            title: "changed", edits: [.replaceText(DocumentExamples.block(0), "changed")]))))
        barrier.resume.signal()
        XCTAssertEqual(barrier.done.wait(timeout: .now() + 10), .success); finished = true
        let snapshot = try barrier.result()
        XCTAssertEqual(snapshot.status, .complete)
        XCTAssertEqual(snapshot.hit(for: task.definition.reference.object)?.object, task.definition.reference)
        XCTAssertEqual(snapshot.hit(for: record.metadata.reference.object)?.object, record.metadata.reference)
        let first = try snapshot.page(query: snapshot.query, limit: 1)
        _ = try ContentSearchExamples.record(writer, index: 1)
        let second = try snapshot.page(query: snapshot.query, after: XCTUnwrap(first.next), limit: 1)
        XCTAssertEqual(first.items.count + second.items.count, 2)
        XCTAssertNil(second.next)
        XCTAssertEqual(try ContentSearchExamples.search(reader).knownCount, 1)
        for hit in first.items + second.items {
            XCTAssertThrowsError(try reader.openSearchHit(snapshot, object: hit.object.object, location: .title)) {
                XCTAssertEqual($0 as? ContentSearchError, .staleHit)
            }
        }
    }

    func testCancellationDuringReadAndDuringTitleOnlyObjectNeverReportsComplete() throws {
        for pauseOnTask in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let task = try TaskAggregateExamples.snapshot(title: "needle title")
            try store.createTask(task.definition, occurrence: task.occurrence)
            let cancellation = ContentSearchCancellation()
            store.queue.writeWithoutTransaction { db in
                db.trace { event in
                    guard case .statement(let statement) = event else { return }
                    let target = pauseOnTask ? "SELECT revision, payload, recycled FROM tasks" :
                        "SELECT o.library,o.object,o.kind FROM objects o LEFT JOIN collections c"
                    if statement.sql.hasPrefix(target) { cancellation.cancel() }
                }
            }
            let snapshot = try store.search(.init(query: ContentSearchExamples.query()), cancellation: cancellation)
            XCTAssertTrue(cancellation.isCancelled)
            XCTAssertEqual(snapshot.status, .cancelled)
            XCTAssertEqual(snapshot.knownCount, 0)
        }
    }
}

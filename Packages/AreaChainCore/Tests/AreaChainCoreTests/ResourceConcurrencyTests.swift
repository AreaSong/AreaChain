import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class ResourceConcurrencyTests: XCTestCase {
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) { lock.lock(); defer { lock.unlock() }; values.append(value) }
        func read() -> [String] { lock.lock(); defer { lock.unlock() }; return values }
    }
    func testTwoConnectionsStageSameBytesThenPublishDistinctResources() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                let store = index == 0 ? first : second
                let (request, _) = try ResourceExamples.stage(store, index: index)
                guard case .committed = try store.commitResource(request) else { return results.add("unexpected") }
                results.add("committed")
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read(), ["committed", "committed"])
        XCTAssertEqual(try first.listResources(limit: 20).items.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: ResourceExamples.bytesRoot(fixture).path)
            .filter { $0.hasPrefix("blob-") }.count, 1)
    }
    func testTwoConnectionsOneRequestCommitExactlyOnce() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let (request, original) = try ResourceExamples.stage(first), results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                switch try (index == 0 ? first : second).commitResource(request) {
                case .committed: results.add("committed")
                case .alreadyCommitted: results.add("original")
                default: results.add("unexpected")
                }
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read().sorted(), ["committed", "original"])
        XCTAssertEqual(try first.listResources(limit: 20).items, [original])
    }
    func testResourceAndTaskCompetingForGlobalRequestCannotBothCommit() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let (resource, _) = try ResourceExamples.stage(first), results = Results()
        let task = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot()), reference: resource.reference)
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                if index == 0 {
                    switch try first.commitResource(resource) {
                    case .committed: results.add("committed")
                    case .rejected(.requestIdentityMismatch): results.add("mismatch")
                    default: results.add("unexpected")
                    }
                } else {
                    switch try second.commit(task) {
                    case .committed: results.add("committed")
                    case .rejected(.requestIdentityMismatch): results.add("mismatch")
                    default: results.add("unexpected")
                    }
                }
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read().sorted(), ["committed", "mismatch"])
    }
    func testLostFeedbackIsResolvedAfterConnectionReopenWithoutExecutingAgain() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let (request, original) = try ResourceExamples.stage(first)
        _ = try first.commitResource(request)
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let resolved = try XCTUnwrap(reopened.resolveResource(request.reference))
        XCTAssertEqual(try ResourceExamples.output(resolved), original)
        XCTAssertEqual(try ResourceExamples.output(reopened.commitResource(request)), original)
        XCTAssertEqual(try reopened.listResources(limit: 20).items.count, 1)
    }
    func testDeleteJournalCommitBusyIsIndeterminateAndOriginalPreparedRequestCanRetry() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let (request, original) = try ResourceExamples.stage(store)
        let reader = try DatabaseQueue(path: fixture.url.path)
        let acquired = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let results = Results()
        DispatchQueue.global().async {
            defer { done.signal() }
            do { try reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM resources"); acquired.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { results.add("readerFailed") }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 5) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(acquired.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(try store.commitResource(request), .indeterminate(request.reference))
        XCTAssertNil(try store.resolveResource(request.reference))
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 5), .success); finished = true
        XCTAssertEqual(results.read(), [])
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), original)
    }
}

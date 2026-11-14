import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class RecordConcurrencyTests: XCTestCase {
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) { lock.lock(); defer { lock.unlock() }; values.append(value) }
        func read() -> [String] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testTaskAndRecordCompetingForOneGlobalRequestHaveOnlyOneCommittedKind() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let reference = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let task = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot()), reference: reference)
        let record = RecordPersistenceExamples.operation(.create(try RecordPersistenceExamples.snapshot()), reference: reference)
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                if index == 0 {
                    switch try first.commit(task) {
                    case .committed: results.add("committed")
                    case .rejected(.requestIdentityMismatch): results.add("mismatch")
                    default: results.add("unexpected")
                    }
                } else {
                    switch try second.commitRecord(record) {
                    case .committed: results.add("committed")
                    case .rejected(.requestIdentityMismatch): results.add("mismatch")
                    default: results.add("unexpected")
                    }
                }
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read().sorted(), ["committed", "mismatch"])
    }

    func testTwoRecordConnectionsReplayTheSameRequestWithoutAnotherCreation() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let request = RecordPersistenceExamples.operation(.create(try RecordPersistenceExamples.snapshot()))
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                switch try (index == 0 ? first : second).commitRecord(request) {
                case .committed: results.add("committed")
                case .alreadyCommitted: results.add("original")
                default: results.add("unexpected")
                }
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read().sorted(), ["committed", "original"])
        XCTAssertEqual(try first.listRecords(limit: 10).items.count, 1)
        XCTAssertEqual(try first.resolveRecord(request.reference), try second.resolveRecord(request.reference))
    }

    func testRecordCommitBusyIsIndeterminateAndResolvingDoesNotInventAResult() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        let acquired = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let results = Results()
        DispatchQueue.global().async {
            defer { done.signal() }
            do { try reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM records"); acquired.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { results.add("readerFailed") }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 5) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(acquired.wait(timeout: .now() + 5), .success)
        let request = RecordPersistenceExamples.operation(.create(try RecordPersistenceExamples.snapshot()))
        XCTAssertEqual(try store.commitRecord(request), .indeterminate(request.reference))
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 5), .success); finished = true
        XCTAssertEqual(results.read(), [])
        XCTAssertNil(try store.resolveRecord(request.reference))
        XCTAssertEqual(try store.listRecords(limit: 10).items, [])
        _ = try RecordPersistenceExamples.output(store.commitRecord(request))
        XCTAssertEqual(try store.listRecords(limit: 10).items.count, 1)
    }
}

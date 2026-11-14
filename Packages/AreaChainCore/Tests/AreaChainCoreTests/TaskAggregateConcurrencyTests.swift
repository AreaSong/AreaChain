import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class TaskAggregateConcurrencyTests: XCTestCase {
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Result<CommitOutcome<TaskAggregateSnapshot>, Error>] = []
        func append(_ value: Result<CommitOutcome<TaskAggregateSnapshot>, Error>) { lock.lock(); defer { lock.unlock() }; values.append(value) }
        func read() -> [Result<CommitOutcome<TaskAggregateSnapshot>, Error>] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testTwoConnectionsSubmittingSameRequestHaveOneCommitAndOneOriginalReceipt() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let snapshot = try TaskAggregateExamples.snapshot()
        let request = TaskAggregateExamples.request(.create(snapshot))
        let attempts = Attempts()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            attempts.append(Result { try (index == 0 ? first : second).commit(request) })
        }
        let results = try attempts.read().map { try $0.get() }
        let committed = results.compactMap { if case .committed(let receipt) = $0 { return receipt }; return nil }
        let repeated = results.compactMap { if case .alreadyCommitted(let receipt) = $0 { return receipt }; return nil }
        XCTAssertEqual(committed.count, 1)
        XCTAssertEqual(repeated, committed)
        XCTAssertEqual(try first.listTasks(limit: 10).items, [snapshot])
        XCTAssertEqual(try second.resolve(request.reference), try first.resolve(request.reference))
    }

    func testIndependentRequestsCompeteForCombinedEditWithOneCASWinner() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let initial = try TaskAggregateExamples.snapshot()
        _ = try first.commit(TaskAggregateExamples.request(.create(initial)))
        let second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let requests = (0..<2).map { TaskAggregateExamples.request(TaskAggregateExamples.edit(initial, title: "标题\($0)", body: "正文\($0)")) }
        let attempts = Attempts()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            attempts.append(Result { try (index == 0 ? first : second).commit(requests[index]) })
        }
        let results = try attempts.read().map { try $0.get() }
        XCTAssertEqual(results.filter { if case .committed = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(results.filter { $0 == .rejected(.expectedStateMismatch) }.count, 1)
        let saved = try XCTUnwrap(first.readTask(initial.occurrence.reference))
        let body = try TaskAggregateExamples.body(saved)
        XCTAssertTrue((saved.definition.title == "标题0" && body == "正文0") ||
            (saved.definition.title == "标题1" && body == "正文1"))
        XCTAssertEqual(try second.readTask(initial.occurrence.reference), saved)
    }

    func testCommitBusyReportsIndeterminateAndResolveDoesNotInventResult() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope,
                                           busyTimeout: 0.01, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        let acquired = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let attempts = Attempts()
        DispatchQueue.global().async {
            defer { done.signal() }
            do {
                try reader.read { db in
                    _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks")
                    acquired.signal()
                    guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
                }
            } catch { attempts.append(.failure(error)) }
        }
        var readerFinished = false
        defer {
            release.signal()
            if !readerFinished { _ = done.wait(timeout: .now() + 5) }
            try? reader.close(); try? store.close()
        }
        XCTAssertEqual(acquired.wait(timeout: .now() + 5), .success)
        let initial = try TaskAggregateExamples.snapshot()
        let request = TaskAggregateExamples.request(.create(initial))
        XCTAssertEqual(try store.commit(request), .indeterminate(request.reference))
        release.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        readerFinished = true
        XCTAssertTrue(attempts.read().isEmpty)
        XCTAssertNil(try store.resolve(request.reference))
        XCTAssertNil(try store.readTask(initial.occurrence.reference))
        XCTAssertEqual(try TaskAggregateExamples.output(store.commit(request)), initial)
    }
}

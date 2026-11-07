import ApplicationCore
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class TaskStoreConcurrencyTests: XCTestCase {
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Result<OccurrenceMutation, TaskPersistenceError>] = []
        func append(_ value: Result<OccurrenceMutation, TaskPersistenceError>) { lock.lock(); defer { lock.unlock() }; values.append(value) }
        func read() -> [Result<OccurrenceMutation, TaskPersistenceError>] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testIndependentConnectionsCompeteForSameExpectedRevisionWithOneWinner() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let original = try fixture.seed(first)
        let second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let attempts = Attempts()
        let fact = try DomainExamples.fact(500)
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                let result = try (index == 0 ? first : second).applyOccurrence(original.reference,
                    command: index == 0 ? .complete : .cancel, context: DomainExamples.edit(), fact: fact)
                attempts.append(.success(result))
            } catch { attempts.append(.failure(error as? TaskPersistenceError ?? .unavailable)) }
        }
        let results = attempts.read()
        let saved = results.compactMap { try? $0.get().occurrence }
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(results.filter { if case .failure(.staleRevision) = $0 { return true }; return false }.count, 1)
        let winner = try XCTUnwrap(saved.first)
        XCTAssertTrue([OccurrenceState.completed, .cancelled].contains(winner.state))
        XCTAssertEqual(winner.facts.count, 1)
        XCTAssertEqual(try first.readOccurrence(original.reference), winner)
        XCTAssertEqual(try second.readOccurrence(original.reference), winner)
    }

    func testRealWriteLockReportsBusyWithoutPublishingCandidate() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open(busyTimeout: 0.01)
        let original = try fixture.seed(store)
        let holder = try DatabaseQueue(path: fixture.url.path)
        let acquired = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let failures = Attempts()
        var finished = false
        DispatchQueue.global().async {
            defer { done.signal() }
            do {
                try holder.write { db in
                    try db.execute(sql: "UPDATE tasks SET revision = revision")
                    acquired.signal()
                    guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
                }
            } catch { failures.append(.failure(.unavailable)) }
        }
        defer {
            release.signal()
            if !finished { _ = done.wait(timeout: .now() + 5) }
            try? holder.close(); try? store.close()
        }
        XCTAssertEqual(acquired.wait(timeout: .now() + 5), .success)
        XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(500))) { XCTAssertEqual($0 as? TaskPersistenceError, .busy) }
        release.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        finished = true
        XCTAssertEqual(failures.read().count, 0)
        XCTAssertEqual(try store.readOccurrence(original.reference), original)
    }
}

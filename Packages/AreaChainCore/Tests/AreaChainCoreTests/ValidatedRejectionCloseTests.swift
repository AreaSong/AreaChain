import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ValidatedRejectionCloseTests: XCTestCase {
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var failure: Error?
        func set(_ error: Error) { lock.lock(); defer { lock.unlock() }; failure = error }
        var error: Error? { lock.lock(); defer { lock.unlock() }; return failure }
    }

    private func waitUntil(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return predicate()
    }

    func testCloseWhileImmediateBeginWaitsPreventsSemanticRefusalFromResealing() throws {
        let fixture = try TaskStoreExamples()
        let trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 3, auditTrace: trace)
        defer { try? store.close() }
        let original = try fixture.seed(store)
        let external = try DatabaseQueue(path: fixture.url.path)
        defer { try? external.close() }
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), holderDone = DispatchSemaphore(value: 0)
        let holder = Outcome()
        DispatchQueue.global().async {
            defer { holderDone.signal() }
            do { try external.write { _ in
                entered.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { holder.set(error) }
        }
        defer { release.signal() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        let offset = trace.snapshot.entries.count
        let operation = Outcome(), closed = Outcome()
        let operationDone = DispatchSemaphore(value: 0), closeDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { operationDone.signal() }
            do { _ = try store.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100)) }
            catch { operation.set(error) }
        }
        XCTAssertTrue(waitUntil { trace.snapshot.entries.dropFirst(offset).contains { $0.sql.lowercased().contains("begin immediate") } })
        DispatchQueue.global().async {
            defer { closeDone.signal() }
            do { try store.close() } catch { closed.set(error) }
        }
        XCTAssertTrue(waitUntil { !store.auditSnapshot.hasCommittedRecord })
        release.signal()
        XCTAssertEqual(operationDone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(closeDone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(holderDone.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(operation.error as? TaskPersistenceError, .staleRevision)
        XCTAssertNil(closed.error); XCTAssertNil(holder.error)
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        let statements = trace.snapshot.entries.dropFirst(offset).map { $0.sql.lowercased() }
        XCTAssertTrue(statements.contains { $0.hasPrefix("rollback") })
        XCTAssertFalse(statements.contains { $0.hasPrefix("commit") })
        XCTAssertThrowsError(try store.readConnectionSettings()) { XCTAssertEqual($0 as? TaskPersistenceError, .unavailable) }
    }
}

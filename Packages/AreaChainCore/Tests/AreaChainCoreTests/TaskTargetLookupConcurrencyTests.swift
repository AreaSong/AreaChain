import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskTargetLookupConcurrencyTests: XCTestCase {
    private final class ReadBarrier: @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var armed = true
        private var expired = false
        private var value: Result<TaskAggregateSnapshot, Error>?

        func pauseOnce() {
            lock.lock()
            let pause = armed; armed = false
            lock.unlock()
            guard pause else { return }
            entered.signal()
            if resume.wait(timeout: .now() + 10) != .success { lock.lock(); expired = true; lock.unlock() }
        }
        func finish(_ result: Result<TaskAggregateSnapshot, Error>) {
            lock.lock(); value = result; lock.unlock(); done.signal()
        }
        func result() throws -> TaskAggregateSnapshot {
            lock.lock(); defer { lock.unlock() }
            XCTAssertFalse(expired)
            return try XCTUnwrap(value).get()
        }
    }

    func testNameReadKeepsOneDatabaseSnapshotWhileAnotherConnectionChangesTitleAndBody() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let initial = try XCTUnwrap(TaskTargetLookupExamples.seed(first, count: 1).first)
        let writer = try fixture.open()
        defer { try? first.close(); try? writer.close() }
        let barrier = ReadBarrier()
        // 借用遵守永久失格标记；trace 只在该已借连接上暂停固定查询，不新增产品数据库闭包。
        first.queue.writeWithoutTransaction { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT library, object FROM tasks WHERE library =") { barrier.pauseOnce() }
            }
        }
        DispatchQueue.global().async { barrier.finish(Result { try first.readTarget(.name(initial.definition.title)) }) }
        var finished = false
        defer { barrier.resume.signal(); if !finished { _ = barrier.done.wait(timeout: .now() + 10) } }
        XCTAssertEqual(barrier.entered.wait(timeout: .now() + 10), .success)
        let changed = try TaskAggregateExamples.output(writer.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.edit(initial, title: "Changed", body: "Changed body"))))
        barrier.resume.signal()
        XCTAssertEqual(barrier.done.wait(timeout: .now() + 10), .success)
        finished = true
        let read = try barrier.result()
        XCTAssertEqual(read, initial)
        XCTAssertEqual(try writer.readTarget(.name("Changed")), changed)
        XCTAssertThrowsError(try first.readTarget(.name(initial.definition.title))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .missingTarget)
        }
        let stale = TaskAggregateExamples.request(TaskAggregateExamples.edit(read))
        XCTAssertEqual(try first.commit(stale), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try writer.readTarget(.occurrence(initial.occurrence.reference)), changed)
    }

    func testOneReadSnapshotDoesNotMixInAConcurrentSameNameInsertion() throws {
        let fixture = try TaskStoreExamples()
        let reader = try fixture.open()
        let initial = try XCTUnwrap(TaskTargetLookupExamples.seed(reader, count: 1).first)
        let writer = try fixture.open()
        defer { try? reader.close(); try? writer.close() }
        let barrier = ReadBarrier()
        reader.queue.writeWithoutTransaction { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT library, object FROM tasks WHERE library =") { barrier.pauseOnce() }
            }
        }
        DispatchQueue.global().async { barrier.finish(Result { try reader.readTarget(.name(initial.definition.title)) }) }
        var finished = false
        defer { barrier.resume.signal(); if !finished { _ = barrier.done.wait(timeout: .now() + 10) } }
        XCTAssertEqual(barrier.entered.wait(timeout: .now() + 10), .success)
        let duplicate = try TaskAggregateExamples.snapshot(999, title: initial.definition.title)
        _ = try writer.commit(TaskAggregateExamples.request(.create(duplicate)))
        barrier.resume.signal()
        XCTAssertEqual(barrier.done.wait(timeout: .now() + 10), .success)
        finished = true
        XCTAssertEqual(try barrier.result(), initial)
        XCTAssertThrowsError(try reader.readTarget(.name(initial.definition.title))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName)
        }
    }

    func testSubsequentOccurrenceChangeRejectsFrozenStateRequest() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let initial = try XCTUnwrap(TaskTargetLookupExamples.seed(first, count: 1).first)
        let read = try first.readTarget(.definition(initial.definition.reference.object))
        let writer = try fixture.open()
        defer { try? first.close(); try? writer.close() }
        let completed = try TaskAggregateExamples.output(writer.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(initial, command: .complete))))
        let stale = TaskAggregateExamples.request(try TaskAggregateExamples.state(read, command: .complete))
        XCTAssertEqual(try first.commit(stale), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.readTarget(.occurrence(read.occurrence.reference)), completed)
        XCTAssertEqual(completed.occurrence.facts.count, 1)
    }

    func testUnrelatedTitleAndBodyChangeDoesNotAddAnExtraStateCASDependency() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let initial = try XCTUnwrap(TaskTargetLookupExamples.seed(first, count: 1).first)
        let read = try first.readTarget(.name(initial.definition.title))
        let writer = try fixture.open()
        defer { try? first.close(); try? writer.close() }
        let renamed = try TaskAggregateExamples.output(writer.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(initial))))
        let completed = try TaskAggregateExamples.output(first.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(read, command: .complete))))
        XCTAssertEqual(completed.definition, renamed.definition)
        XCTAssertEqual(completed.document, renamed.document)
        XCTAssertEqual(completed.occurrence.state, .completed)
        XCTAssertEqual(completed.occurrence.facts.count, 1)
    }
}

import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class CapturedImportConcurrencyTests: XCTestCase {
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
        func read() -> [String] { lock.lock(); defer { lock.unlock() }; return values }
    }
    private final class BarrierSource: ResourceByteSource, @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let data = Data("captured A".utf8)
        var byteCount: Int { data.count }
        private let lock = NSLock()
        private var paused = false
        func read(offset: Int, maximumByteCount: Int) throws -> Data {
            lock.lock(); let pause = !paused; paused = true; lock.unlock()
            if pause { entered.signal(); guard resume.wait(timeout: .now() + 10) == .success else { throw ResourceValidation.invalidVersion } }
            return data.subdata(in: offset..<min(offset + maximumByteCount, data.count))
        }
    }
    func testOtherKindClaimBetweenReadAndStageIsRejectedInsideWriteTransaction() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), other = try fixture.open()
        defer { try? first.close(); try? other.close() }
        let input = try CaptureExamples.input(), source = BarrierSource(), done = DispatchSemaphore(value: 0), results = Results()
        DispatchQueue.global().async {
            defer { done.signal() }
            do {
                let result = try first.prepareCapturedImport(input, bytes: source)
                results.add(result == .rejected(.requestIdentityMismatch) ? "rejected" : "unexpected")
            } catch { results.add("failed") }
        }
        var finished = false
        defer { source.resume.signal(); if !finished { _ = done.wait(timeout: .now() + 10) } }
        XCTAssertEqual(source.entered.wait(timeout: .now() + 10), .success)
        let task = try TaskAggregateExamples.snapshot()
        _ = try other.commit(TaskAggregateExamples.request(.create(task), reference: input.reference))
        source.resume.signal(); XCTAssertEqual(done.wait(timeout: .now() + 10), .success); finished = true
        XCTAssertEqual(results.read(), ["rejected"])
        XCTAssertNil(try first.readCapturedImport(input.reference)); XCTAssertEqual(try other.readTask(task.occurrence.reference), task)
    }
    func testConcurrentDifferentSourcesForOneHeaderNeverOverwriteTheWinnerAndPublishOnce() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let input = try CaptureExamples.input(), results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                let source = CaptureExamples.Source(index == 0 ? "captured A" : "captured B")
                let outcome = try (index == 0 ? first : second).prepareCapturedImport(input, bytes: source)
                if case .prepared = outcome { results.add("prepared") } else { results.add("refused") }
            } catch { results.add("refused") }
        }
        XCTAssertTrue(results.read().contains("prepared"))
        let original = try XCTUnwrap(first.readCapturedImport(input.reference))
        XCTAssertEqual(try first.listCapturedImports(limit: 10).items, [original])
        let bytes = try first.openCapturedImport(input.reference).source.read(offset: 0, maximumByteCount: 100)
        XCTAssertTrue([Data("captured A".utf8), Data("captured B".utf8)].contains(bytes))
        let published = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                switch try (index == 0 ? first : second).publishCapturedImport(input.reference) {
                case .committed: published.add("committed")
                case .alreadyCommitted: published.add("original")
                default: published.add("unexpected")
                }
            } catch { published.add("failed") }
        }
        XCTAssertEqual(published.read().sorted(), ["committed", "original"])
        XCTAssertEqual(try first.listResources(limit: 10).items.count, 1)
        XCTAssertEqual(try first.readCapturedImport(input.reference)?.request, original.request)
    }
    func testPrepareCommitBusyIsIndeterminateNotARecoverablePreparedClaim() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0), results = Results()
        DispatchQueue.global().async {
            defer { done.signal() }
            do { try reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM captured_imports"); entered.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { results.add("readerFailed") }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 5) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        let input = try CaptureExamples.input(), source = CaptureExamples.Source()
        XCTAssertEqual(try store.prepareCapturedImport(input, bytes: source), .indeterminate(input.reference))
        XCTAssertNil(try store.readCapturedImport(input.reference)); XCTAssertNil(try store.resolveCapturedImport(input.reference))
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 5), .success); finished = true
        XCTAssertEqual(results.read(), [])
        _ = try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: source))
        let reads = source.reads
        _ = try store.publishCapturedImport(input.reference); XCTAssertEqual(source.reads, reads)
    }
}

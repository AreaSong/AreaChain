import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class OCRConcurrencyTests: XCTestCase {
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) { lock.lock(); defer { lock.unlock() }; values.append(value) }
        func read() -> [String] { lock.lock(); defer { lock.unlock() }; return values }
    }
    func testTwoConnectionsCommitOneFrozenPageRequestOnlyOnce() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let initial = try OCRStoreExamples.seed(first)
        let result = try OCRExamples.result(initial.definition, ordinal: 0)
        let request = OCRStoreExamples.change(initial, edit: .recordPage(ordinal: 0, result: result))
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                switch try (index == 0 ? first : second).commitOCR(request) {
                case .committed: results.add("committed")
                case .alreadyCommitted: results.add("original")
                default: results.add("unexpected")
                }
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read().sorted(), ["committed", "original"])
        XCTAssertEqual(try first.readOCRJob(initial.definition.reference)?.pages[0].attempts.count, 1)
    }
    func testCompetingDifferentPageResultsUseJobCASInsteadOfLastWriterWins() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let initial = try OCRStoreExamples.seed(first), results = Results()
        let requests = try ["first", "second"].map { text in OCRStoreExamples.change(initial,
            edit: .recordPage(ordinal: 0, result: try OCRExamples.result(initial.definition, ordinal: 0, text: text))) }
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                switch try (index == 0 ? first : second).commitOCR(requests[index]) {
                case .committed: results.add("committed")
                case .rejected(.expectedStateMismatch): results.add("conflict")
                default: results.add("unexpected")
                }
            } catch { results.add("failed") }
        }
        XCTAssertEqual(results.read().sorted(), ["committed", "conflict"])
    }
    func testLostTargetReceiptResolvesOriginalDurableBindingAfterConnectionReopen() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let initial = try OCRStoreExamples.seed(first, pages: 1)
        let job = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(initial,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(initial.definition, ordinal: 0)))))
        let metadata = try RecordPersistenceExamples.metadata(DomainExamples.numberedObject(50_000))
        let target = try OCRRecordPreparation.newRecord(job: job, request: RecordPersistenceExamples.request(metadata.reference.object.library),
            metadata: metadata, documentRevision: .fresh(), sectionTitles: ["source · page 1"])
        _ = try first.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.record(target))))
        _ = try first.commitRecord(target); try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let recovered = try XCTUnwrap(reopened.readOCRJob(job.definition.reference))
        guard case .record(let original) = recovered.bindings.first?.request else { return XCTFail("必须找回原目标请求") }
        let result = try XCTUnwrap(reopened.resolveRecord(original.reference))
        let saved = try RecordPersistenceExamples.output(result)
        XCTAssertEqual(try RecordPersistenceExamples.output(reopened.commitRecord(original)), saved)
        XCTAssertEqual(try reopened.listRecords(limit: 10).items.count, 1)
        XCTAssertEqual(recovered.bindings.first?.sourceRevision, job.revision)
    }
    func testCommitBusyIsUnknownAndResolveDoesNotInventAnOCRResult() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let initial = try OCRStoreExamples.seed(store)
        let result = try OCRExamples.result(initial.definition, ordinal: 0)
        let request = OCRStoreExamples.change(initial, edit: .recordPage(ordinal: 0, result: result))
        let reader = try DatabaseQueue(path: fixture.url.path)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let results = Results()
        DispatchQueue.global().async {
            defer { done.signal() }
            do { try reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM ocr_jobs"); entered.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { results.add("failed") }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 5) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(try store.commitOCR(request), .indeterminate(request.reference)); XCTAssertNil(try store.resolveOCR(request.reference))
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 5), .success); finished = true
        XCTAssertEqual(results.read(), [])
        XCTAssertEqual(try OCRStoreExamples.output(store.commitOCR(request)).pages[0].attempts.count, 1)
    }
}

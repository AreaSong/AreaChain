import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class OCRPersistenceTests: XCTestCase {
    func testPageFailureReopenDiscoverResumeAndHumanRevisionPreserveEarlierResults() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let initial = try OCRStoreExamples.seed(first)
        let firstPage = try OCRExamples.result(initial.definition, ordinal: 0, state: .noText)
        let empty = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(initial, edit: .recordPage(ordinal: 0, result: firstPage))))
        let failure = try OCRExamples.result(initial.definition, ordinal: 1, state: .failed(.recognitionFailed))
        let stopped = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(empty, edit: .recordPage(ordinal: 1, result: failure))))
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let discovered = try reopened.listOCRJobs(source: initial.definition.pages[0].source, limit: 10, after: nil)
        XCTAssertEqual(discovered.items, [stopped]); XCTAssertEqual(stopped.pages[0].text, ""); XCTAssertTrue(stopped.isStopped)
        let resumed = try OCRStoreExamples.output(reopened.commitOCR(OCRStoreExamples.change(stopped, edit: .resume)))
        let recovered = try OCRStoreExamples.output(reopened.commitOCR(OCRStoreExamples.change(resumed,
            edit: .recordPage(ordinal: 1, result: OCRExamples.result(initial.definition, ordinal: 1)))))
        let revised = try OCRStoreExamples.output(reopened.commitOCR(OCRStoreExamples.change(recovered,
            edit: .revisePage(ordinal: 1, text: "人工修正 e\u{301}"))))
        XCTAssertEqual(revised.pages[0], stopped.pages[0]); XCTAssertEqual(revised.pages[1].attempts.count, 2)
        XCTAssertEqual(revised.pages[1].text, "人工修正 e\u{301}")
        XCTAssertEqual(try reopened.readOCRJob(initial.definition.reference), revised)
    }
    func testReplayWrongPayloadOrderConfigAndDuplicateReceiptDoNotReexecute() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let initial = try OCRStoreExamples.seed(store), result = try OCRExamples.result(initial.definition, ordinal: 0)
        let request = OCRStoreExamples.change(initial, edit: .recordPage(ordinal: 0, result: result))
        let saved = try OCRStoreExamples.output(store.commitOCR(request))
        XCTAssertEqual(try OCRStoreExamples.output(store.commitOCR(request)), saved)
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(initial, edit: .resume, reference: request.reference)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(initial, edit: .resume)), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(saved, edit: .recordPage(ordinal: 0, result: result))), .rejected(.invalidInput))
        let wrong = try OCRPageResult(input: initial.definition.pages[1], configuration: OCRExamples.configuration(languages: ["en-US"]),
            attempt: UUID(), state: .noText, observations: [])
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(saved, edit: .recordPage(ordinal: 1, result: wrong))), .rejected(.invalidInput))
        XCTAssertEqual(try store.readOCRJob(initial.definition.reference), saved)
    }
    func testOldBindingsRemainAfterHumanRevisionAndAnotherExplicitOutputWithoutWritingTargets() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let initial = try OCRStoreExamples.seed(store, pages: 1)
        let completed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(initial,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(initial.definition, ordinal: 0)))))
        let firstTarget = try RecordPersistenceExamples.operation(.create(RecordPersistenceExamples.snapshot()))
        let bound = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(completed, edit: .bindTarget(.record(firstTarget)))))
        let beforeRevision = try store.readBusinessHistory()
        XCTAssertEqual(beforeRevision.events.map(\.kind), [.resource])
        let revised = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(bound, edit: .revisePage(ordinal: 0, text: "later"))))
        let secondTarget = try RecordPersistenceExamples.operation(.create(RecordPersistenceExamples.snapshot(1)))
        let second = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(revised, edit: .bindTarget(.record(secondTarget)))))
        XCTAssertEqual(second.bindings.first, bound.bindings.first); XCTAssertEqual(second.bindings.last?.sourceRevision, revised.revision)
        XCTAssertNil(try store.resolveRecord(firstTarget.reference)); XCTAssertNil(try store.readRecord(firstTarget.mutation.target))
        XCTAssertEqual(try store.readOCRJob(initial.definition.reference)?.bindings.count, 2)
        XCTAssertEqual(try store.readBusinessHistory().events.map(\.kind), [.ocrRevision, .resource])
    }

    func testBindingCannotPublishTimingOrChangeTheTask() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let completed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        let snapshot = try TaskAggregateExamples.snapshot(2_000)
        _ = try store.commit(TaskAggregateExamples.request(.create(snapshot)))
        let patch = OccurrenceTimingPatch(deadline: .set(.instant(try DomainExamples.instant(200))))
        let target = TaskAggregateExamples.request(.timing(.init(reference: snapshot.occurrence.reference, patch: patch,
            context: .init(expectedRevision: snapshot.occurrence.revision, newRevision: .fresh()))))
        let binding = OCRStoreExamples.change(completed, edit: .bindTarget(.task(target)))
        XCTAssertEqual(try store.commitOCR(binding), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveOCR(binding.reference))
        XCTAssertNil(try store.resolve(target.reference))
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), completed)
        XCTAssertEqual(try store.readTask(snapshot.occurrence.reference), snapshot)
    }
}

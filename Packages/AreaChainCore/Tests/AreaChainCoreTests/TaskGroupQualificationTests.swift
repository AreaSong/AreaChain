import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import LocalData
import XCTest

extension TaskGroupPersistenceTests {
    func testFilteredRootCannotReuseOldSelectionButFreshSelectionCompletesOnlyPendingChildren() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let root = try seed(0, store), leaf = try seed(1, store), outside = try seed(2, store)
        try link(leaf, parent: root, store)
        let done = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(root, command: .complete))))
        let request = try group(root, store, time: 1000)
        let query = FilteredTaskListQuery(filter: .init(tags: .untagged))
        let previous = try store.listFilteredTasks(query, limit: 10, after: nil, cancellation: .init())
        let ticket = TaskListFilterSelection(reference: root.occurrence.reference, evidence: previous.evidence)
        _ = try TaskAggregateExamples.output(other.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(outside))))
        XCTAssertEqual(try store.commitTaskGroup(request, requiring: ticket), .rejected(.expectedStateMismatch))
        let fresh = try store.listFilteredTasks(query, limit: 10, after: nil, cancellation: .init())
        let eligible = TaskListFilterSelection(reference: root.occurrence.reference, evidence: fresh.evidence)
        guard case .committed(let receipt) = try store.commitTaskGroup(request, requiring: eligible) else {
            return XCTFail("当前根行应可执行")
        }
        XCTAssertEqual(receipt.output.retained, [done.occurrence])
        XCTAssertEqual(receipt.output.changed.map(\.occurrence.reference), [leaf.occurrence.reference])
        XCTAssertEqual(try store.commitTaskGroup(request, requiring: eligible), .alreadyCommitted(receipt))
    }

    func testUncommittedOCRBindingBlocksGroupUsingItsRequestIdentity() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), job = try correctedGroupOCRJob(store)
        let request = try group(root, store, time: 2000)
        let target = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot(4)), reference: request.reference)
        _ = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.task(target)))))
        XCTAssertNil(try store.resolveTaskGroup(request.reference))
        XCTAssertEqual(try store.commitTaskGroup(request, requiring: nil), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readOccurrence(root.occurrence.reference), root.occurrence)
    }

    func testUncommittedRecordOCRBindingBlocksGroupHistoryWithoutConsumingEitherIntent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), job = try correctedGroupOCRJob(store)
        guard case .committed = try store.commitTaskGroup(group(root, store, time: 2000), requiring: nil),
              case .readyTaskGroup(let target) = try store.readBusinessHistory().undo else {
            return XCTFail("需要整组历史候选")
        }
        let command = target.prepare(reference: reference(), direction: .undo, at: try DomainExamples.instant(2100))
        let at = try DomainExamples.instant(2100)
        let metadata = try RecordMetadata(reference: .init(object: DomainExamples.numberedObject(8), revision: .fresh()), title: nil,
            day: .init(year: 2026, month: 11, day: 15), createdAt: at, modifiedAt: at)
        let record = try OCRRecordPreparation.newRecord(job: job, request: command.reference, metadata: metadata,
            documentRevision: .fresh(), sectionTitles: ["Synthetic"])
        let jobWithBinding = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.record(record)))))
        XCTAssertEqual(jobWithBinding.bindings.last?.request.reference, command.reference)
        XCTAssertNil(try store.resolveTaskGroupHistory(command.reference))
        XCTAssertEqual(try store.commitTaskGroupHistory(command), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readOccurrence(root.occurrence.reference)?.state, .completed)
    }

    private func correctedGroupOCRJob(_ store: TemporaryTaskStore) throws -> OCRJobSnapshot {
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let read = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        return try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(read,
            edit: .revisePage(ordinal: 0, text: "Corrected source text"))))
    }
}

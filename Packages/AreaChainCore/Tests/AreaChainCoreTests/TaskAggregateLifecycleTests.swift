import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskAggregateLifecycleTests: XCTestCase {
    func testCreateEditCompleteReopenAndClosedConnectionResolve() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let initial = try TaskAggregateExamples.snapshot()
        let create = TaskAggregateExamples.request(.create(initial))
        let created = try store.commit(create)
        XCTAssertEqual(try TaskAggregateExamples.output(created), initial)
        XCTAssertEqual(try store.readTask(initial.occurrence.reference), initial)
        let edited = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(initial))))
        XCTAssertEqual(edited.definition.title, "修改标题")
        XCTAssertEqual(edited.occurrence, initial.occurrence)
        let complete = TaskAggregateExamples.request(try TaskAggregateExamples.state(edited, command: .complete))
        let completed = try TaskAggregateExamples.output(store.commit(complete))
        let reopened = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(completed, command: .reopen, time: 600))))
        XCTAssertEqual(reopened.occurrence.state, .pending)
        XCTAssertEqual(reopened.occurrence.facts.map(\.command), [.complete, .reopen])
        try store.close()
        let second = try fixture.open()
        defer { try? second.close() }
        XCTAssertEqual(try second.readTask(initial.occurrence.reference), reopened)
        XCTAssertEqual(try TaskAggregateExamples.output(XCTUnwrap(second.resolve(create.reference))), initial)
        XCTAssertEqual(try TaskAggregateExamples.output(XCTUnwrap(second.resolve(complete.reference))), completed)
        XCTAssertEqual(try TaskAggregateExamples.output(second.commit(create)), initial)
        XCTAssertEqual(try second.readTask(initial.occurrence.reference), reopened)
    }

    func testLostFeedbackIsResolvedAfterConnectionReopenWithoutRepeatingWrite() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let initial = try TaskAggregateExamples.snapshot()
        let request = TaskAggregateExamples.request(.create(initial))
        _ = try store.commit(request)
        try store.close()
        let next = try fixture.open()
        defer { try? next.close() }
        guard case .alreadyCommitted(let receipt) = try next.resolve(request.reference) else { return XCTFail("应找到原提交") }
        XCTAssertEqual(receipt.output, initial)
        XCTAssertEqual(try next.commit(request), .alreadyCommitted(receipt))
        XCTAssertEqual(try next.listTasks(limit: 10).items, [initial])
        XCTAssertNil(try next.resolve(TaskAggregateExamples.request(.create(initial)).reference))
    }

    func testNoChangeResultSurvivesTargetChangesAndConnectionReopen() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let initial = try TaskAggregateExamples.snapshot()
        _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
        let done = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(initial, command: .complete))))
        let same = TaskAggregateExamples.request(try TaskAggregateExamples.state(done, command: .complete, time: 700))
        guard case .noChange(let originalReceipt) = try store.commit(same) else { return XCTFail("应保存无变化结果") }
        let reopened = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(done, command: .reopen))))
        try store.close()
        let next = try fixture.open()
        defer { try? next.close() }
        XCTAssertEqual(try next.commit(same), .noChange(originalReceipt))
        XCTAssertEqual(try next.resolve(same.reference), .noChange(originalReceipt))
        XCTAssertEqual(try next.readTask(initial.occurrence.reference), reopened)
        XCTAssertEqual(reopened.occurrence.facts.count, 2)
    }

    func testBoundedKeysetListHasStableReferencesAndValidatesScopeAndPageSize() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        XCTAssertEqual(try store.listTasks(limit: 2), .init(items: [], next: nil))
        let expected = try (0..<5).map { try TaskAggregateExamples.snapshot($0) }
        for item in expected.reversed() { _ = try store.commit(TaskAggregateExamples.request(.create(item))) }
        let first = try store.listTasks(limit: 2)
        let second = try store.listTasks(limit: 2, after: first.next)
        let third = try store.listTasks(limit: 2, after: second.next)
        XCTAssertEqual(first.items + second.items + third.items, expected)
        XCTAssertEqual(first.next, expected[1].occurrence.reference)
        XCTAssertEqual(second.next, expected[3].occurrence.reference)
        XCTAssertNil(third.next)
        for limit in [-1, 0, 201, Int.max] {
            XCTAssertThrowsError(try store.listTasks(limit: limit)) { XCTAssertEqual($0 as? TaskAggregateError, .invalidPageSize) }
        }
        let wrong = OccurrenceRef(task: .init(library: .fresh(), object: expected[0].definition.reference.object.object), occurrence: .fresh())
        XCTAssertThrowsError(try store.listTasks(limit: 2, after: wrong)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        XCTAssertThrowsError(try store.readTask(wrong)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
    }

    func testCanonicalUnicodeTitlesAndBodyAreDifferentRequestsEvenWhenSwiftStringsCompareEqual() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let first = try TaskAggregateExamples.snapshot(title: "é", body: "é")
        let second = try TaskAggregateExamples.snapshot(title: "e\u{301}", body: "e\u{301}")
        let request = TaskAggregateExamples.request(.create(first))
        let other = TaskAggregateExamples.request(.create(second), reference: request.reference)
        XCTAssertEqual(first.definition.title, second.definition.title)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(request, other)
        XCTAssertNotEqual(try TaskAggregateCoding.encode(request), try TaskAggregateCoding.encode(other))
        _ = try store.commit(request)
        XCTAssertEqual(try store.commit(other), .rejected(.requestIdentityMismatch))
        let edit = TaskAggregateExamples.edit(first, title: "é", body: "é")
        guard case .edit(let original) = edit else { return XCTFail("应为编辑") }
        let changed = TaskAggregateEdit(reference: original.reference, title: "e\u{301}", expectedDefinition: original.expectedDefinition,
            newDefinition: original.newDefinition, documentContext: original.documentContext, documentEdits: original.documentEdits)
        XCTAssertNotEqual(original, changed)
        let editRequest = TaskAggregateExamples.request(edit)
        _ = try store.commit(editRequest)
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.edit(changed), reference: editRequest.reference)),
                       .rejected(.requestIdentityMismatch))
    }
}

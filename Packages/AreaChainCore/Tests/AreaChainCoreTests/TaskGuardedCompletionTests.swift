import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import TaskStoreCoding
import XCTest

final class TaskGuardedCompletionTests: XCTestCase {
    func testGuardIsCanonicalRequestIdentityAndReopensWithOriginalReceipt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let item = try TaskAggregateExamples.snapshot()
        _ = try store.commit(TaskAggregateExamples.request(.create(item)))
        let guardValue = TaskCompletionTargetRevision(definition: item.definition.reference.revision, document: item.document.revision)
        let request = try completion(item, target: guardValue)
        guard case .state(let edit) = request.mutation else { return XCTFail("预期状态请求") }
        let plain = LocalTaskRequest(reference: request.reference, mutation: .state(.init(reference: edit.reference, command: edit.command,
            context: edit.context, fact: edit.fact)))
        let guardedBytes = try TaskAggregateCoding.encode(request), plainBytes = try TaskAggregateCoding.encode(plain)
        XCTAssertEqual(try TaskAggregateCoding.request(from: guardedBytes), request)
        XCTAssertEqual(try TaskAggregateCoding.request(from: plainBytes), plain)
        let guardedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: guardedBytes) as? [String: Any])
        let plainJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: plainBytes) as? [String: Any])
        XCTAssertEqual(guardedJSON["format"] as? Int, 3)
        XCTAssertEqual(plainJSON["format"] as? Int, 1)
        XCTAssertFalse(String(decoding: plainBytes, as: UTF8.self).contains("completionTarget"))

        guard case .committed(let receipt) = try store.commit(request) else { return XCTFail("预期原提交已确认") }
        XCTAssertEqual(receipt.output.occurrence.state, .completed)
        XCTAssertEqual(try store.commit(plain), .rejected(.requestIdentityMismatch))
        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.resolve(request.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try reopened.commit(request), .alreadyCommitted(receipt))
        let changedTarget = TaskCompletionTargetRevision(definition: .fresh(), document: item.document.revision)
        let changed = LocalTaskRequest(reference: request.reference, mutation: .state(.init(reference: edit.reference, command: edit.command,
            context: edit.context, fact: edit.fact, completionTarget: changedTarget)))
        XCTAssertEqual(try reopened.commit(changed), .rejected(.requestIdentityMismatch))
    }

    func testDifferentConnectionChangesDefinitionOrDocumentWithoutAdvancingExecution() throws {
        for changeDefinition in [false, true] {
            let fixture = try TaskStoreExamples(), observer = try fixture.open(), other = try fixture.open()
            defer { try? observer.close(); try? other.close() }
            let item = try TaskAggregateExamples.snapshot()
            _ = try observer.commit(TaskAggregateExamples.request(.create(item)))
            let captured = try observer.readTarget(.definition(item.definition.reference.object))
            let request = try completion(captured, target: .init(definition: captured.definition.reference.revision,
                document: captured.document.revision))
            let document = DocumentEditContext(owner: item.document.owner, expectedRevision: item.document.revision, newRevision: .fresh())
            if changeDefinition {
                let edit = TaskAggregateEdit(reference: item.occurrence.reference, title: "New title",
                    expectedDefinition: item.definition.reference.revision, newDefinition: .fresh(), documentContext: document, documentEdits: [])
                _ = try TaskAggregateExamples.output(other.commit(TaskAggregateExamples.request(.edit(edit))))
            } else {
                _ = try other.applyDocument([.replaceText(try XCTUnwrap(item.document.blocks.first).id, "Changed Body")], context: document)
            }
            XCTAssertEqual(try observer.commit(request), .rejected(.expectedStateMismatch))
            XCTAssertNil(try observer.resolve(request.reference))
            let current = try XCTUnwrap(observer.readTask(item.occurrence.reference))
            XCTAssertEqual(current.occurrence, captured.occurrence)
            XCTAssertEqual(current.definition.reference != captured.definition.reference, changeDefinition)
            XCTAssertEqual(current.document.version != captured.document.version, !changeDefinition)
        }
    }

    private func completion(_ item: TaskAggregateSnapshot, target: TaskCompletionTargetRevision) throws -> LocalTaskRequest {
        try TaskAggregateExamples.request(.state(.init(reference: item.occurrence.reference, command: .complete,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(500), completionTarget: target)))
    }
}

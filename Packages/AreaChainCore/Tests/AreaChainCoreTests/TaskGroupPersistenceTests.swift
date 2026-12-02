import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskGroupPersistenceTests: XCTestCase {
    func testThroughRecycledMiddleOneEffectAndReopenedUndoRedoRestoreOriginalFacts() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        let other = try fixture.open()
        defer { try? other.close(); try? store.close() }
        let root = try seed(0, store), middle = try seed(1, store), leaf = try seed(2, store), outside = try seed(3, store)
        try link(middle, parent: root, store); try link(leaf, parent: middle, store)
        let started = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(leaf, command: .start))))
        let archived = try lifecycle(middle.definition.reference, recycled: true, at: 900, other)

        let before = try store.readBusinessHistory().total
        let request = try group(root, store, time: 1000)
        let outcome = try store.commitTaskGroup(request, requiring: nil)
        guard case .committed(let receipt) = outcome else { return XCTFail("整组提交未确认：\(outcome)") }
        XCTAssertEqual(receipt.output.changed.map(\.occurrence.reference), [root.occurrence.reference, leaf.occurrence.reference])
        XCTAssertEqual(try store.readBusinessHistory().total, before + 1)
        XCTAssertEqual(try store.readBusinessHistory().events.first?.kind, .taskGroup)
        XCTAssertNil(try store.readOccurrence(middle.occurrence.reference))
        XCTAssertEqual(try store.inspectRecycledTaskDefinition(archived.definition.reference), archived)
        XCTAssertEqual(try store.readOccurrence(outside.occurrence.reference), outside.occurrence)
        XCTAssertEqual(try other.commitTaskGroup(request, requiring: nil), .alreadyCommitted(receipt))
        XCTAssertEqual(try other.resolveTaskGroup(request.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try other.resolve(request.reference), .rejected(.requestIdentityMismatch))

        let undo = try restore(.undo, store, at: 1100)
        XCTAssertEqual(undo.output.map(\.occurrence.state), [.pending, .inProgress])
        XCTAssertEqual(try other.readOccurrence(started.occurrence.reference), undo.output[1].occurrence)
        let redo = try restore(.redo, other, at: 1200)
        XCTAssertEqual(redo.output.map(\.occurrence.effectiveState), receipt.output.changed.map(\.occurrence.effectiveState))
        XCTAssertEqual(try store.readBusinessHistory().total, before + 3)

        try store.close(); try other.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readOccurrence(leaf.occurrence.reference), redo.output[1].occurrence)
        guard case .alreadyCommitted(let resolved)? = try reopened.resolveTaskGroupHistory(redo.command.reference) else {
            return XCTFail("重开后未取得原重做回执")
        }
        XCTAssertEqual(resolved.output, redo)
        let noChange = try group(root, reopened, time: 1300)
        guard case .noChange(let unchanged) = try reopened.commitTaskGroup(noChange, requiring: nil) else {
            return XCTFail("全组已完成应只登记无变化结果")
        }
        XCTAssertEqual(unchanged.output.retained.map(\.reference), [root.occurrence.reference, leaf.occurrence.reference])
        XCTAssertEqual(try reopened.readBusinessHistory().total, before + 3)
    }

    func testRecycledMiddleABAAndConcurrentMembershipRejectTheFrozenRequest() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), other = try fixture.open()
        defer { try? first.close(); try? other.close() }
        let root = try seed(0, first), middle = try seed(1, first), leaf = try seed(2, first), extra = try seed(3, first)
        try link(middle, parent: root, first); try link(leaf, parent: middle, first)
        var current = try lifecycle(middle.definition.reference, recycled: true, at: 900, other)
        let original = try group(root, first, time: 1000)
        current = try lifecycle(current.definition.reference, recycled: false, at: 1100, other)
        _ = try lifecycle(current.definition.reference, recycled: true, at: 1200, other)
        let recovered = try group(root, first, time: 1300)
        XCTAssertEqual(original.snapshot.graphRevision, recovered.snapshot.graphRevision)
        XCTAssertEqual(original.snapshot.nodes.map(\.occurrence), recovered.snapshot.nodes.map(\.occurrence))
        XCTAssertNotEqual(original.snapshot.nodes.map(\.lifecycle), recovered.snapshot.nodes.map(\.lifecycle))
        XCTAssertEqual(try first.commitTaskGroup(original, requiring: nil), .rejected(.expectedStateMismatch))
        try link(extra, parent: leaf, other)
        XCTAssertEqual(try first.commitTaskGroup(recovered, requiring: nil), .rejected(.expectedStateMismatch))
        XCTAssertNil(try first.resolveTaskGroup(original.reference))
        XCTAssertNil(try first.resolveTaskGroup(recovered.reference))
        XCTAssertEqual(try first.readOccurrence(root.occurrence.reference), root.occurrence)
    }

    func testMiddleWriteFailureRollsBackAllMembersRevisionsAndReceipt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store), leaf = try seed(2, store)
        try link(child, parent: root, store); try link(leaf, parent: child, store)
        let request = try group(root, store, time: 1000)
        let before = try counts(store)
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER fail_group_member BEFORE UPDATE ON main.occurrences
                WHEN NEW.task='\(child.definition.reference.object.object.rawValue.uuidString)'
                BEGIN SELECT RAISE(ABORT,'synthetic group write failure'); END
                """)
        }
        XCTAssertThrowsError(try store.commitTaskGroup(request, requiring: nil))
        XCTAssertEqual(try counts(store), before)
        XCTAssertNil(try store.resolveTaskGroup(request.reference))
        XCTAssertEqual(try store.readOccurrence(root.occurrence.reference), root.occurrence)
        XCTAssertEqual(try store.readOccurrence(leaf.occurrence.reference), leaf.occurrence)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER temp.fail_group_member") }
        guard case .committed = try store.commitTaskGroup(request, requiring: nil) else { return XCTFail("相同请求未能继续") }
    }

    func testLaterChildAndNewHistoryBranchDoNotEnterOriginalRedo() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let root = try seed(0, first), child = try seed(1, first), extra = try seed(2, first)
        try link(child, parent: root, first)
        let request = try group(root, first, time: 1000)
        guard case .committed(let original) = try first.commitTaskGroup(request, requiring: nil) else {
            return XCTFail("需要组回执")
        }
        _ = try restore(.undo, first, at: 1100)
        guard case .readyTaskGroup(let candidate) = try first.readBusinessHistory().redo else { return XCTFail("需要整组重做") }
        let redo = candidate.prepare(reference: reference(), direction: .redo, at: try DomainExamples.instant(1200))
        try link(extra, parent: root, second)
        XCTAssertEqual(try first.commitTaskGroupHistory(redo), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.resolveTaskGroup(request.reference), .alreadyCommitted(original))
        XCTAssertEqual(try first.readOccurrence(root.occurrence.reference)?.state, .pending)
        XCTAssertEqual(try first.readOccurrence(child.occurrence.reference)?.state, .pending)
        XCTAssertEqual(try first.readOccurrence(extra.occurrence.reference), extra.occurrence)
        XCTAssertEqual(try first.readBusinessHistory().redo, .empty)
    }

    func testExplicitCancellationAfterSecondSQLiteWriteRollsBackTheGroup() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store), leaf = try seed(2, store)
        try link(child, parent: root, store); try link(leaf, parent: child, store)
        let request = try group(root, store, time: 1000), before = try counts(store)
        let cancellation = ContentSearchCancellation()
        try store.queue.write { db in
            db.add(function: DatabaseFunction("cancel_group_fixture", argumentCount: 0) { _ in
                cancellation.cancel()
                return nil
            })
            try db.execute(sql: """
                CREATE TEMP TRIGGER cancel_group_member AFTER UPDATE ON main.occurrences
                WHEN NEW.task='\(child.occurrence.reference.task.object.rawValue.uuidString)'
                BEGIN SELECT cancel_group_fixture(); END
                """)
        }
        XCTAssertThrowsError(try store.commitTaskGroup(request, requiring: nil, cancellation: cancellation)) {
            XCTAssertEqual($0 as? ContentSearchError, .cancelled)
        }
        XCTAssertTrue(cancellation.isCancelled)
        XCTAssertEqual(try counts(store), before)
        XCTAssertNil(try store.resolveTaskGroup(request.reference))
        for member in [root, child, leaf] {
            XCTAssertEqual(try store.readOccurrence(member.occurrence.reference), member.occurrence)
        }
    }

    func seed(_ index: Int, _ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(TaskAggregateExamples.snapshot(index)))))
    }

    func link(_ child: TaskAggregateSnapshot, parent: TaskAggregateSnapshot, _ store: TemporaryTaskStore) throws {
        let object = child.definition.reference.object
        let current = try store.readTaskRelations(object, limit: 1)
        let request = TaskParentRequest(reference: reference(), child: object, parent: parent.definition.reference.object,
            context: .init(expectedRevision: current.assignment.revision, newRevision: .fresh()))
        guard case .committed = try store.commitTaskParent(request) else { throw TaskGroupFailure.incompleteTree }
    }

    func lifecycle(_ definition: ObjectRevisionRef, recycled: Bool, at time: Double,
                   _ store: TemporaryTaskStore) throws -> TaskDefinitionContent {
        let request = try TaskLifecycleRequest(reference: reference(), expected: definition, revision: .fresh(),
            recycled: recycled, effectiveAt: Instant(Date(timeIntervalSinceReferenceDate: time)))
        guard case .committed(let result) = try store.commitTaskLifecycle(request) else { throw TaskGroupFailure.staleTree }
        return result.output
    }

    func group(_ root: TaskAggregateSnapshot, _ store: TemporaryTaskStore, time: Double) throws -> TaskGroupRequest {
        try store.readTaskGroup(root.occurrence.reference, cancellation: nil).prepare(reference: reference(), fact: DomainExamples.fact(time))
    }

    func restore(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore, at time: Double) throws -> TaskGroupHistoryApplied {
        guard case .readyTaskGroup(let target) = try store.readBusinessHistory().availability(direction) else {
            throw TaskGroupFailure.invalidRequest
        }
        let request = try target.prepare(reference: reference(), direction: direction,
            at: Instant(Date(timeIntervalSinceReferenceDate: time)))
        guard case .committed(let result) = try store.commitTaskGroupHistory(request) else {
            throw TaskGroupFailure.invalidRequest
        }
        return result.output
    }

    func counts(_ store: TemporaryTaskStore) throws -> [Int] {
        try store.queue.read { db in
            try ["requests", "business_effects", "occurrence_revisions"].map { table in
                try XCTUnwrap(Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)"))
            }
        }
    }

    func reference() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}

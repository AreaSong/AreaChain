import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskParentHistoryTests: XCTestCase {
    func testSetMoveDetachAndReopenReplayOnlyTheOneEdgeAtCurrentGraphRevision() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let child = try seed(0, store), first = try seed(1, store), second = try seed(2, store)
        let finished = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(child, command: .complete))))
        let set = try move(child, to: first, store)
        let moved = try move(child, to: second, store)
        let detached = try move(child, to: nil, store)
        let before = try store.readBusinessHistory().total
        var revisions = Set([set.output.revision, moved.output.revision, detached.output.revision])
        let restoration = try apply(.undo, store)
        XCTAssertEqual(restoration.output.assignment.parent, second.definition.reference.object)
        XCTAssertTrue(revisions.insert(restoration.output.assignment.revision).inserted)
        for expected in [first.definition.reference.object, nil] {
            let output = try apply(.undo, store).output.assignment
            XCTAssertEqual(output.parent, expected)
            XCTAssertTrue(revisions.insert(output.revision).inserted)
        }
        for expected in [first.definition.reference.object, second.definition.reference.object, nil] {
            let output = try apply(.redo, store).output.assignment
            XCTAssertEqual(output.parent, expected)
            XCTAssertTrue(revisions.insert(output.revision).inserted)
        }
        XCTAssertEqual(try store.readBusinessHistory().total, before + 6)
        XCTAssertEqual(try store.readTask(child.occurrence.reference), finished)
        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.commitTaskParentHistory(restoration.output.command), .alreadyCommitted(restoration))
        XCTAssertEqual(try reopened.resolveTaskParentHistory(restoration.request), .alreadyCommitted(restoration))
        XCTAssertNil(try reopened.readTaskRelations(child.definition.reference.object, limit: 1).assignment.parent)
        XCTAssertEqual(try reopened.resolveTaskParent(restoration.request), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try reopened.resolveTaskParentHistory(detached.request), .rejected(.requestIdentityMismatch))
    }

    func testGroupThenMoveThenUndoMoveWithNewGraphThenUndoGroup() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let root = try seed(0, store), child = try seed(1, store), outsider = try seed(2, store)
        let linked = try move(child, to: root, store)
        let request = try store.readTaskGroup(root.occurrence.reference, cancellation: nil)
            .prepare(reference: ref(), fact: DomainExamples.fact(1000))
        guard case .committed = try store.commitTaskGroup(request, requiring: nil) else {
            return XCTFail("需要整组提交")
        }
        _ = try move(child, to: outsider, other)
        let undone = try apply(.undo, store)
        XCTAssertEqual(undone.output.assignment.parent, root.definition.reference.object)
        XCTAssertNotEqual(undone.output.assignment.revision, linked.output.revision)
        guard case .readyTaskGroup(let group) = try other.readBusinessHistory().undo,
              case .committed(let restored) = try other.commitTaskGroupHistory(group.prepare(
                    reference: ref(), direction: .undo, at: DomainExamples.instant(1200))) else {
            return XCTFail("移边撤销后必须能撤销原整组")
        }
        XCTAssertEqual(restored.output.output.map(\.occurrence.reference), [root.occurrence.reference, child.occurrence.reference])
        XCTAssertEqual(try other.readOccurrence(child.occurrence.reference)?.state, .pending)
        XCTAssertEqual(try other.readOccurrence(outsider.occurrence.reference), outsider.occurrence)
    }

    func testPreparedHistoryCannotMoveAfterAnotherConnectionChangesGraph() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let root = try seed(0, store), child = try seed(1, store), outsider = try seed(2, store)
        _ = try move(child, to: root, store)
        let original = try command(.undo, store)
        _ = try move(outsider, to: root, other)
        XCTAssertEqual(try store.commitTaskParentHistory(original), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveTaskParentHistory(original.reference))
        let later = try apply(.undo, store)
        XCTAssertEqual(later.output.assignment.child, outsider.definition.reference.object)
        let fresh = try apply(.undo, store)
        XCTAssertEqual(fresh.output.assignment.child, child.definition.reference.object)
        XCTAssertNil(fresh.output.assignment.parent)
    }

    func testFailedHistoryReceiptRollsBackEdgeAndRevisionAndKeepsOriginalRequestRetryable() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store)
        let linked = try move(child, to: root, store)
        let request = try command(.undo, store)
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER stop_parent_history BEFORE INSERT ON main.requests
                WHEN NEW.kind='taskParentHistory' BEGIN SELECT RAISE(ABORT,'synthetic history failure'); END
                """)
        }
        XCTAssertThrowsError(try store.commitTaskParentHistory(request))
        XCTAssertNil(try store.resolveTaskParentHistory(request.reference))
        XCTAssertEqual(try store.readTaskRelations(child.definition.reference.object, limit: 1).assignment, linked.output)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER temp.stop_parent_history") }
        guard case .committed = try store.commitTaskParentHistory(request) else { return XCTFail("原请求应可继续") }
    }

    func seed(_ index: Int, _ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(TaskAggregateExamples.snapshot(index)))))
    }

    func move(_ child: TaskAggregateSnapshot, to parent: TaskAggregateSnapshot?, _ store: TemporaryTaskStore)
        throws -> CommitReceipt<TaskParentAssignment> {
        let object = child.definition.reference.object
        let relation = try store.readTaskRelations(object, limit: 1)
        let request = TaskParentRequest(reference: ref(), child: object, parent: parent?.definition.reference.object,
            context: .init(expectedRevision: relation.assignment.revision, newRevision: .fresh()))
        guard case .committed(let receipt) = try store.commitTaskParent(request) else { throw TaskPersistenceError.unavailable }
        return receipt
    }

    func command(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore) throws -> TaskParentHistoryCommand {
        guard case .readyTaskParent(let candidate) = try store.readBusinessHistory().availability(direction) else {
            throw TaskPersistenceError.unavailable
        }
        return try candidate.prepare(reference: ref(), direction: direction, at: DomainExamples.instant(1100))
    }

    func apply(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore) throws -> CommitReceipt<TaskParentHistoryApplied> {
        guard case .committed(let receipt) = try store.commitTaskParentHistory(command(direction, store)) else {
            throw TaskPersistenceError.unavailable
        }
        return receipt
    }

    func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}

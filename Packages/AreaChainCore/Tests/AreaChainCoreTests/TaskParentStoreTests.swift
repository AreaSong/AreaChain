import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskParentStoreTests: XCTestCase {
    func testSetMoveDetachAndColdReopenKeepOriginalReceiptsAndExecutionFacts() throws {
        let f = try TaskStoreExamples(), store = try f.open()
        let child = try seed(0, store), first = try seed(1, store), second = try seed(2, store)
        let finished = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(child, command: .complete))))
        let initial = try related(child, in: store).assignment
        let set = request(initial, to: first)
        let linked = try committed(store, set)
        XCTAssertEqual(try related(first, in: store).children, [child.definition])
        let noChange = request(linked.output, to: first)
        XCTAssertEqual(try store.commitTaskParent(noChange), .noChange(.init(request: noChange.reference, output: linked.output)))
        let move = request(linked.output, to: second)
        let moved = try committed(store, move)
        XCTAssertEqual(try store.commitTaskParent(request(initial, to: second)), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.commitTaskParent(request(moved.output, to: first, revision: initial.revision)), .rejected(.invalidInput))
        XCTAssertEqual(try store.commitTaskParent(request(moved.output, to: first, revision: linked.output.revision)), .rejected(.invalidInput))
        _ = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(second, command: .complete))))
        XCTAssertEqual(try store.readTask(child.occurrence.reference), finished)
        XCTAssertEqual(try store.readTask(first.occurrence.reference), first)
        try store.close()

        let reopened = try f.open(); defer { try? reopened.close() }
        XCTAssertEqual(try related(child, in: reopened).parent, second.definition)
        XCTAssertEqual(try reopened.commitTaskParent(set), .alreadyCommitted(linked))
        XCTAssertEqual(try reopened.resolveTaskParent(move.reference), .alreadyCommitted(moved))
        XCTAssertEqual(try related(child, in: reopened).assignment, moved.output)
        _ = try committed(reopened, request(moved.output, to: nil))
        XCTAssertNil(try related(child, in: reopened).parent)
        XCTAssertTrue(try related(second, in: reopened).children.isEmpty)
        XCTAssertEqual(try reopened.readTask(child.occurrence.reference), finished)
    }

    func testCyclesWrongScopeWrongRequestKindAndIneligibleEndpoints() throws {
        let f = try TaskStoreExamples(), store = try f.open(); defer { try? store.close() }
        let a = try seed(0, store), b = try seed(1, store), c = try seed(2, store)
        let base = try related(a, in: store).assignment
        XCTAssertEqual(try store.commitTaskParent(request(base, to: a)), .rejected(.invalidInput))
        let foreign = ObjectRef(library: .fresh(), object: .fresh())
        let own = TaskParentRequest(reference: ref(base.child), child: base.child, parent: foreign,
                                    context: .init(expectedRevision: base.revision, newRevision: .fresh()))
        XCTAssertEqual(try store.commitTaskParent(own), .rejected(.scopeMismatch))
        let missing = TaskParentRequest(reference: ref(base.child), child: base.child,
            parent: .init(library: base.child.library, object: .fresh()), context: own.context)
        XCTAssertEqual(try store.commitTaskParent(missing), .rejected(.expectedStateMismatch))
        let wrongKind = try TaskAggregateExamples.request(TaskAggregateExamples.state(a, command: .complete))
        _ = try TaskAggregateExamples.output(store.commit(wrongKind))
        let reused = TaskParentRequest(reference: wrongKind.reference, child: base.child,
                                      parent: b.definition.reference.object, context: own.context)
        XCTAssertEqual(try store.commitTaskParent(reused), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveTaskParent(wrongKind.reference), .rejected(.requestIdentityMismatch))
        _ = try committed(store, request(base, to: b))
        _ = try committed(store, request(related(b, in: store).assignment, to: c))
        let cycle = request(try related(c, in: store).assignment, to: a)
        XCTAssertEqual(try store.commitTaskParent(cycle), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveTaskParent(cycle.reference))
        let repeated = try repeating(b.definition)
        XCTAssertThrowsError(try store.updateDefinition(repeated, expectedRevision: b.definition.reference.revision))
        _ = try committed(store, request(related(a, in: store).assignment, to: nil))
        _ = try committed(store, request(related(b, in: store).assignment, to: nil))
        try store.updateDefinition(repeated, expectedRevision: b.definition.reference.revision)
        XCTAssertEqual(try store.readDefinition(b.definition.reference.object), repeated)
        XCTAssertEqual(try store.commitTaskParent(request(related(a, in: store).assignment, to: b)), .rejected(.invalidInput))
    }

    func testDatabaseCursorTracksDirectChildrenAndOlderGraphRevisionCannotContinue() throws {
        let f = try TaskStoreExamples(), store = try f.open(); defer { try? store.close() }
        let a = try seed(0, store), b = try seed(1, store), c = try seed(2, store), d = try seed(3, store)
        for child in [b, c, d] { _ = try committed(store, request(related(child, in: store).assignment, to: a)) }
        let owner = a.definition.reference.object
        let first = try store.readTaskRelations(owner, limit: 1)
        let tail = try store.readTaskRelations(owner, limit: 2, after: XCTUnwrap(first.next))
        XCTAssertEqual((first.children + tail.children).map(\.reference.object), [b, c, d].map(\.definition.reference.object))
        XCTAssertNil(tail.next)
        XCTAssertThrowsError(try store.readTaskRelations(b.definition.reference.object, limit: 1, after: first.next))
        _ = try committed(store, request(related(d, in: store).assignment, to: c))
        XCTAssertThrowsError(try store.readTaskRelations(owner, limit: 1, after: first.next))
        XCTAssertEqual(try related(a, in: store).children, [b.definition, c.definition])
    }

    func testTwoConnectionsAndJournalFailureKeepOneGraphAndNoOrphanRequest() throws {
        let f = try TaskStoreExamples(), store = try f.open(); defer { try? store.close() }
        let a = try seed(0, store), b = try seed(1, store)
        let other = try f.open(); defer { try? other.close() }
        let left = try request(related(a, in: store).assignment, to: b)
        let right = try request(related(b, in: other).assignment, to: a)
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER abort_parent_receipt BEFORE INSERT ON requests
                WHEN NEW.kind='taskParent' BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
                """)
        }
        XCTAssertThrowsError(try store.commitTaskParent(left))
        XCTAssertNil(try other.resolveTaskParent(left.reference))
        XCTAssertEqual(try related(a, in: other).assignment.revision, left.context.expectedRevision)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER abort_parent_receipt") }
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER replace_parent_receipt AFTER INSERT ON requests WHEN NEW.kind='taskParent'
                BEGIN UPDATE requests SET commit_id='00000000-0000-4000-8000-000000000777'
                WHERE library=NEW.library AND invocation=NEW.invocation AND request=NEW.request; END
                """)
        }
        XCTAssertThrowsError(try store.commitTaskParent(left)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertNil(try other.resolveTaskParent(left.reference))
        XCTAssertEqual(try related(a, in: other).assignment.revision, left.context.expectedRevision)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER replace_parent_receipt") }
        _ = try committed(store, left)
        XCTAssertEqual(try other.commitTaskParent(right), .rejected(.expectedStateMismatch))
        XCTAssertNil(try other.resolveTaskParent(right.reference))
        XCTAssertEqual(try other.resolve(left.reference), .rejected(.requestIdentityMismatch))
        let mismatched = TaskParentRequest(reference: left.reference, child: left.child, parent: nil, context: left.context)
        XCTAssertEqual(try other.commitTaskParent(mismatched), .rejected(.requestIdentityMismatch))
    }

    func testHistoryAuditWithRepeatedMovesAndAnIndependentPagedRead() throws {
        let f = try TaskStoreExamples(), store = try f.open(); defer { try? store.close() }
        let tasks = try (0..<48).map { try seed($0, store) }
        var revision = try related(tasks[0], in: store).assignment.revision
        let children = tasks[2..<26]
        for root in tasks.prefix(2) {
            for (offset, child) in children.enumerated() {
                let prior = root == tasks[0] ? nil : tasks[0].definition.reference.object
                let baseline = TaskParentAssignment(child: child.definition.reference.object, parent: prior, revision: revision)
                revision = try committed(store, request(baseline, to: root)).output.revision
                if offset % 6 == 0 { XCTAssertEqual(try related(root, in: store).assignment.revision, revision) }
            }
        }
        let page = try store.readTaskRelations(tasks[1].definition.reference.object, limit: 10)
        let tail = try store.readTaskRelations(tasks[1].definition.reference.object, limit: 20, after: XCTUnwrap(page.next))
        XCTAssertEqual(Set((page.children + tail.children).map(\.reference.object)), Set(children.map(\.definition.reference.object)))
        XCTAssertTrue(try related(tasks[0], in: store).children.isEmpty)
    }

    private func seed(_ index: Int, _ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(TaskAggregateExamples.snapshot(index)))))
    }

    private func related(_ item: TaskAggregateSnapshot, in store: TemporaryTaskStore) throws -> TaskParentRelations {
        try store.readTaskRelations(item.definition.reference.object, limit: 20)
    }

    private func ref(_ object: ObjectRef) -> CommitRequestRef {
        .init(library: object.library, invocation: .fresh(), request: .fresh())
    }

    private func request(_ child: TaskParentAssignment, to parent: TaskAggregateSnapshot?,
                         revision: ObjectRevision = .fresh()) -> TaskParentRequest {
        .init(reference: ref(child.child), child: child.child, parent: parent?.definition.reference.object,
              context: .init(expectedRevision: child.revision, newRevision: revision))
    }

    private func committed(_ store: TemporaryTaskStore, _ request: TaskParentRequest) throws -> CommitReceipt<TaskParentAssignment> {
        guard case .committed(let receipt) = try store.commitTaskParent(request) else {
            throw TaskPersistenceError.unavailable
        }
        return receipt
    }

    private func repeating(_ item: TaskDefinition) throws -> TaskDefinition {
        try .init(reference: .init(object: item.reference.object, revision: .fresh()), title: item.title, kind: .repeating)
    }
}

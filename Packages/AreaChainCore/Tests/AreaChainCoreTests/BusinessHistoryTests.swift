import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

final class BusinessHistoryTests: XCTestCase {
    func testMultipleRenamesUndoRedoAcrossReopenWithDistinctRevisions() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let a = try create(first), b = try rename(a, to: "B", on: first), c = try rename(b, to: "C", on: first)
        try first.close()
        let store = try fixture.open(); defer { try? store.close() }
        let undoC = try prepare(.undo, in: store)
        let backB = try apply(undoC, in: store)
        let noChange = try request(backB.collection, title: "B")
        guard case .noChange = try store.commitCollection(noChange) else { return XCTFail("Expected no change") }
        let backA = try apply(prepare(.undo, in: store), in: store)
        let forwardB = try apply(prepare(.redo, in: store), in: store)
        let forwardC = try apply(prepare(.redo, in: store), in: store)
        let snapshots = [a, b, c, backB.collection, backA.collection, forwardB.collection, forwardC.collection]
        XCTAssertEqual(snapshots.map(\.title), ["A", "B", "C", "B", "A", "B", "C"])
        XCTAssertEqual(Set(snapshots.map(\.reference)).count, 7)
        XCTAssertTrue(snapshots.allSatisfy { $0.reference.object == a.reference.object && $0.createdAt == a.createdAt && $0.members == a.members })
        XCTAssertEqual(try store.readCollection(a.reference.object), forwardC.collection)
        let events = try store.readBusinessHistory().events.reversed()
        XCTAssertEqual(events.map(\.kind), [.collection, .collectionRename, .collectionRename, .undo, .undo, .redo, .redo])
        XCTAssertEqual(events.compactMap(\.source), [3, 2, 2, 3])
        let historical = try store.resolveBusinessHistory(undoC.reference)
        XCTAssertEqual(try store.commitBusinessHistory(undoC), historical)
        XCTAssertEqual(try store.resolveCollection(undoC.reference), .rejected(.requestIdentityMismatch))
        let changed = BusinessHistoryCommand(reference: undoC.reference, direction: .redo, candidate: undoC.candidate,
            newRevision: undoC.newRevision, time: undoC.time)
        XCTAssertEqual(try store.commitBusinessHistory(changed), .rejected(.requestIdentityMismatch))
    }

    func testARealNewChangeRefusesFrozenRevisionAndLeavesOriginalBranchFacts() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let a = try create(first), b = try rename(a, to: "B", on: first)
        let stale = try prepare(.undo, in: first)
        let c = try rename(b, to: "C", on: second), freshB = try rename(c, to: "B", on: second)
        XCTAssertNotEqual(freshB.reference, b.reference)
        XCTAssertEqual(try first.commitBusinessHistory(stale), .rejected(.expectedStateMismatch))
        XCTAssertNil(try first.resolveBusinessHistory(stale.reference))
        let undone = try apply(prepare(.undo, in: first), in: first)
        let redo = try prepare(.redo, in: first)
        let changed = try rename(undone.collection, to: "D", on: second)
        XCTAssertEqual(try first.readBusinessHistory().redo, .empty)
        XCTAssertEqual(try first.commitBusinessHistory(redo), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.readCollection(a.reference.object), changed)
        XCTAssertEqual(try first.readBusinessHistory().events.map(\.kind), [.collectionRename, .undo, .collectionRename,
            .collectionRename, .collectionRename, .collection])
    }

    func testPrimitiveTailIsABarrierAndMissingTailFailsClosed() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let b = try rename(create(store), to: "B", on: store)
        let pending = try prepare(.undo, in: store)
        let task = try TaskAggregateExamples.snapshot(200)
        try store.createTask(task.definition, occurrence: task.occurrence)
        try store.createDocument(task.document)
        let result = try store.applyDocument([.replaceText(try XCTUnwrap(task.document.blocks.first).id, "New")], context:
            .init(owner: task.document.owner, expectedRevision: task.document.revision, newRevision: .fresh()))
        let state = try store.readBusinessHistory()
        guard case .blocked(let barrier) = state.undo else { return XCTFail("Expected explicit barrier") }
        XCTAssertEqual(barrier.kind, .primitiveDocumentEdit)
        XCTAssertNil(barrier.request)
        XCTAssertEqual(try store.commitBusinessHistory(pending), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.readCollection(b.reference.object), b)
        XCTAssertNotEqual(result.document, task.document)
        try store.queue.write { try $0.execute(sql: "DELETE FROM business_effects WHERE ordinal=(SELECT max(ordinal) FROM business_effects)") }
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        try store.close()
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testFailedHistoryWriteRollsBackCollectionAndBothFacts() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let b = try rename(create(store), to: "B", on: store)
        let candidate = try prepare(.undo, in: store)
        let before = try store.readBusinessHistory()
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER refuse_history BEFORE UPDATE OF business_head ON store_scope BEGIN
                    SELECT RAISE(ABORT,'synthetic history write refusal');
                END
                """)
        }
        XCTAssertThrowsError(try store.commitBusinessHistory(candidate))
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertEqual(try store.readCollection(b.reference.object), b)
        XCTAssertNil(try store.resolveBusinessHistory(candidate.reference))
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER refuse_history") }
        XCTAssertEqual(try apply(candidate, in: store).collection.title, "A")
    }

    private func create(_ store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        let at = try DomainExamples.instant(100)
        let original = try ManualCollectionSnapshot(reference: .init(object: DomainExamples.numberedObject(10), revision: .fresh()),
            title: "A", createdAt: at, modifiedAt: at, members: [])
        guard case .committed(let result) = try store.commitCollection(.init(reference: ref(), mutation: .create(original))) else {
            throw TaskPersistenceError.corruptRecord
        }
        return result.output
    }

    private func request(_ value: ManualCollectionSnapshot, title: String) throws -> LocalCollectionRequest {
        let changed = try ManualCollectionSnapshot(reference: .init(object: value.reference.object, revision: .fresh()),
            title: title, createdAt: value.createdAt, modifiedAt: value.modifiedAt, members: value.members)
        return .init(reference: ref(), mutation: .replace(changed, expectedRevision: value.reference.revision))
    }

    private func rename(_ value: ManualCollectionSnapshot, to title: String, on store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        guard case .committed(let result) = try store.commitCollection(request(value, title: title)) else { throw TaskPersistenceError.corruptRecord }
        return result.output
    }

    private func prepare(_ direction: BusinessHistoryDirection, in store: TemporaryTaskStore) throws -> BusinessHistoryCommand {
        guard case .ready(let value) = try store.readBusinessHistory().availability(direction) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: ref(), direction: direction, candidate: value, newRevision: .fresh(), time: DomainExamples.instant(200))
    }

    private func apply(_ command: BusinessHistoryCommand, in store: TemporaryTaskStore) throws -> (collection: ManualCollectionSnapshot, event: BusinessHistoryEvent) {
        guard case .committed(let receipt) = try store.commitBusinessHistory(command) else { throw TaskPersistenceError.corruptRecord }
        guard case .collection(let collection) = receipt.output.output else { throw TaskPersistenceError.corruptRecord }
        return (collection, receipt.output.event)
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}

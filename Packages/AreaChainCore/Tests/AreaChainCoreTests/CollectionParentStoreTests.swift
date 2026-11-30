import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class CollectionParentStoreTests: XCTestCase {
    func testSingleParentAndCyclePreserveMembersAcrossRecycleRestoreAndReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let member = try store.createParentExample(4)
        let relation = CollectionMember(id: .fresh(), target: .bookmark(member.reference.object))
        let child = try create(1, in: store, members: [relation])
        let first = try create(2, in: store), second = try create(3, in: store)
        let linked = try request(child, parent: first, on: store)
        let initial = try confirmed(store.commitCollectionParent(linked))
        let same = try request(child, parent: first, on: store)
        let originalNoChange = try store.commitCollectionParent(same)
        guard case .noChange = originalNoChange else { return XCTFail("Expected unchanged graph") }

        let next = try request(first, parent: child, on: store)
        XCTAssertEqual(try store.commitCollectionParent(next), .rejected(.invalidInput))
        let moved = try request(child, parent: second, on: store)
        let assignment = try confirmed(store.commitCollectionParent(moved))
        XCTAssertNotEqual(initial.revision, assignment.revision)
        XCTAssertTrue(try store.readCollectionRelations(first.reference.object, limit: 1, after: nil).children.isEmpty)

        let tombstone = try recycle(second, on: store)
        let held = try store.readCollectionRelations(child.reference.object, limit: 1, after: nil)
        XCTAssertEqual(held.assignment, assignment)
        XCTAssertEqual(held.parent, tombstone)
        XCTAssertTrue(try store.listCollections(limit: 10).items.contains(child))
        XCTAssertThrowsError(try store.readCollectionRelations(second.reference.object, limit: 1, after: nil))
        let staleParent = try request(child, parent: second, on: store)
        XCTAssertEqual(try store.commitCollectionParent(staleParent), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.commitCollectionParent(same), originalNoChange)
        XCTAssertEqual(try confirmed(store.commitCollectionParent(moved)), assignment)
        let restored = try restore(tombstone, on: store)
        XCTAssertEqual(try store.readCollectionRelations(restored.reference.object, limit: 1, after: nil).children, [child])

        try store.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readCollectionRelations(child.reference.object, limit: 1, after: nil).assignment, assignment)
        XCTAssertEqual(try reopened.readCollection(child.reference.object), child)
        XCTAssertEqual(try reopened.readBookmark(member.reference.object), member)
        let saved = try reopened.listCollectionParentHistory(child.reference.object, limit: 1, after: nil)
        XCTAssertEqual(saved.entries.first?.request, moved.reference)
        XCTAssertNotNil(saved.next)
        XCTAssertEqual(try reopened.listCollectionParentHistory(child.reference.object, limit: 2, after: saved.next).entries.map(\.request),
                       [same.reference, linked.reference])
        XCTAssertEqual(try confirmed(reopened.commitCollectionParent(linked)), initial)
    }

    func testGraphAndEndpointCASAcrossConnectionsAndDetachFromRecycledParent() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), external = try fixture.open()
        defer { try? first.close(); try? external.close() }
        let child = try create(1, in: first), parent = try create(2, in: first), other = try create(3, in: first)
        let staleGraph = try request(other, parent: parent, on: first)
        let started = try request(child, parent: parent, on: first)
        let update = try confirmed(external.commitCollectionParent(started))
        XCTAssertEqual(try first.commitCollectionParent(staleGraph), .rejected(.expectedStateMismatch))
        let duplicate = CollectionParentRequest(reference: started.reference, child: child.reference, parent: other.reference, context: started.context)
        XCTAssertEqual(try first.commitCollectionParent(duplicate), .rejected(.requestIdentityMismatch))

        let oldChild = try request(child, parent: other, on: first)
        let renamed = try rename(child, on: external)
        XCTAssertEqual(try first.commitCollectionParent(oldChild), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.readCollectionRelations(renamed.reference.object, limit: 1, after: nil).assignment, update)
        _ = try recycle(parent, on: external)
        let detach = try request(renamed, parent: nil, on: first)
        XCTAssertNil(try confirmed(first.commitCollectionParent(detach)).parent)
        XCTAssertEqual(try first.readCollection(renamed.reference.object), renamed)
        let reused = CollectionParentRequest(reference: ref(), child: renamed.reference, parent: other.reference,
            context: .init(expectedRevision: detach.context.newRevision, newRevision: update.revision))
        XCTAssertEqual(try first.commitCollectionParent(reused), .rejected(.invalidInput))
    }

    func testContinuationRejectsVisibilityChangesDuringARealRead() throws {
        let fixture = try TaskStoreExamples(), reader = try fixture.open(), writer = try fixture.open()
        defer { try? reader.close(); try? writer.close() }
        let owner = try create(1, in: reader), child = try create(2, in: reader), sibling = try create(3, in: reader)
        _ = try confirmed(reader.commitCollectionParent(request(child, parent: owner, on: reader)))
        _ = try confirmed(reader.commitCollectionParent(request(sibling, parent: owner, on: reader)))
        let interleave = StoreReadInterleave()
        let deletion = LocalCollectionRequest(reference: ref(), mutation: .delete(try edit(sibling)))
        reader.queue.writeWithoutTransaction { db in
            db.trace { event in
                // SQLite 已读表元数据并固定 WAL 快照，但未读取直接子集合页。
                if case .statement(let statement) = event, statement.sql == "PRAGMA foreign_key_check" { interleave.pauseReader() }
            }
        }
        DispatchQueue.global().async { interleave.writeWhenReaderPaused { try writer.commitCollection(deletion) } }
        let captured = Result { try reader.readCollectionRelations(owner.reference.object, limit: 1, after: nil) }
        reader.queue.writeWithoutTransaction { $0.trace(options: []) }
        XCTAssertTrue(interleave.committedWhileReading)
        switch captured {
        case .success(let page):
            XCTAssertEqual(page.children, [child])
            let cursor = try XCTUnwrap(page.next)
            XCTAssertThrowsError(try reader.readCollectionRelations(owner.reference.object, limit: 1, after: cursor)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
            }
        case .failure(let error): XCTAssertEqual(error as? TaskPersistenceError, .staleRevision)
        }
        let fresh = try reader.readCollectionRelations(owner.reference.object, limit: 1, after: nil)
        XCTAssertEqual(fresh.children, [child])
        XCTAssertNil(fresh.next)
    }

    func testHistoryCursorAndCanonicalRevisionCannotBeForged() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let child = try create(1, in: store), parent = try create(2, in: store)
        _ = try confirmed(store.commitCollectionParent(request(child, parent: parent, on: store)))
        _ = try confirmed(store.commitCollectionParent(request(child, parent: parent, on: store)))
        let cursor = try XCTUnwrap(store.listCollectionParentHistory(child.reference.object, limit: 1, after: nil).next)
        _ = try rename(parent, on: store)
        XCTAssertThrowsError(try store.listCollectionParentHistory(child.reference.object, limit: 1, after: cursor)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
        }
        let original = try store.readCollectionRelations(child.reference.object, limit: 1, after: nil).assignment.revision.rawValue.uuidString
        try store.queue.write { try $0.execute(sql: "UPDATE collection_parent_state SET revision=lower(revision)") }
        XCTAssertThrowsError(try store.readCollectionRelations(child.reference.object, limit: 1, after: nil)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        try store.queue.write { try $0.execute(sql: "UPDATE collection_parent_state SET revision=?", arguments: [original]) }
        let activeParent = try XCTUnwrap(store.readCollection(parent.reference.object))
        let forged = CollectionParentRequest(reference: ref(), child: .init(object: child.reference.object, revision: .fresh()),
            parent: activeParent.reference, context: .init(expectedRevision: try .init(validating: original), newRevision: .fresh()))
        let value = CollectionParentAssignment(child: child.reference.object, parent: parent.reference.object, revision: forged.context.expectedRevision)
        let record = try CollectionParentRequestRecord(request: forged, baseline: value, output: value, commit: nil)
        try store.queue.write { try record.insert(in: $0) }
        XCTAssertThrowsError(try store.resolveCollectionParent(forged.reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testIssuedCursorsContinueOnlyForTheirOwnerAndConnection() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let parent = try create(1, in: store), child = try create(2, in: store), sibling = try create(3, in: store)
        let linked = try request(child, parent: parent, on: store)
        _ = try confirmed(store.commitCollectionParent(linked))
        _ = try confirmed(store.commitCollectionParent(request(child, parent: parent, on: store)))
        _ = try confirmed(store.commitCollectionParent(request(sibling, parent: parent, on: store)))

        let owner = parent.reference.object, childRef = child.reference.object, siblingRef = sibling.reference.object
        let children = try XCTUnwrap(store.readCollectionRelations(owner, limit: 1, after: nil).next)
        let history = try XCTUnwrap(store.listCollectionParentHistory(childRef, limit: 1, after: nil).next)
        XCTAssertEqual(try store.readCollectionRelations(owner, limit: 1, after: children).children, [sibling])
        XCTAssertEqual(try store.listCollectionParentHistory(childRef, limit: 1, after: history).entries.map(\.request), [linked.reference])
        assertStaleCursor(try store.readCollectionRelations(childRef, limit: 1, after: children))
        assertStaleCursor(try other.readCollectionRelations(owner, limit: 1, after: children))
        assertStaleCursor(try store.listCollectionParentHistory(siblingRef, limit: 1, after: history))
        assertStaleCursor(try other.listCollectionParentHistory(childRef, limit: 1, after: history))
    }

    func testCollectionAndParentRequestsRejectTheOtherKindInBothDirections() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let creation = try creationRequest(1)
        let child = try confirmed(store.commitCollection(creation)), parent = try create(2, in: store)
        let linked = try request(child, parent: parent, on: store)
        let reusedCollection = CollectionParentRequest(reference: creation.reference, child: linked.child,
            parent: linked.parent, context: linked.context)
        XCTAssertEqual(try store.commitCollectionParent(reusedCollection), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveCollectionParent(creation.reference), .rejected(.requestIdentityMismatch))

        let assignment = try confirmed(store.commitCollectionParent(linked))
        let reusedParent = LocalCollectionRequest(reference: linked.reference, mutation: try creationRequest(3).mutation)
        XCTAssertEqual(try store.commitCollection(reusedParent), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveCollection(linked.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try confirmed(XCTUnwrap(store.resolveCollectionParent(linked.reference))), assignment)
        XCTAssertEqual(try confirmed(XCTUnwrap(store.resolveCollection(creation.reference))), child)
    }

    func testEarlierParentRequestCannotClaimAnEndpointRevisionCommittedLater() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let child = try create(1, in: store), parent = try create(2, in: store)
        let original = try request(child, parent: parent, on: store)
        _ = try confirmed(store.commitCollectionParent(original))
        let restored = try restore(recycle(parent, on: store), on: store)
        let forged = CollectionParentRequest(reference: original.reference, child: child.reference,
            parent: restored.reference, context: original.context)
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET input=? WHERE request=?",
                arguments: [try CollectionParentCoding.encode(forged), original.reference.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolveCollectionParent(original.reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testLaterLedgerEntryCannotClaimAnEarlierGraphRevision() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let child = try create(1, in: store), parent = try create(2, in: store), next = try create(3, in: store)
        let first = try confirmed(store.commitCollectionParent(request(child, parent: parent, on: store)))
        let frozen = try request(child, parent: parent, on: store)
        _ = try confirmed(store.commitCollectionParent(request(child, parent: next, on: store)))
        let forged = try CollectionParentRequestRecord(request: frozen, baseline: first, output: first, commit: nil)
        try store.queue.write { try forged.insert(in: $0) }
        XCTAssertThrowsError(try store.resolveCollectionParent(frozen.reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    private func create(_ index: Int, in store: TemporaryTaskStore, members: [CollectionMember] = []) throws -> ManualCollectionSnapshot {
        try confirmed(store.commitCollection(creationRequest(index, members: members)))
    }

    private func creationRequest(_ index: Int, members: [CollectionMember] = []) throws -> LocalCollectionRequest {
        let time = try DomainExamples.instant(100)
        let value = try ManualCollectionSnapshot(reference: .init(object: DomainExamples.numberedObject(index), revision: .fresh()),
            title: "Collection \(index)", createdAt: time, modifiedAt: time, members: members)
        return .init(reference: ref(), mutation: .create(value))
    }

    private func assertStaleCursor<Value>(_ read: @autoclosure () throws -> Value, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try read(), file: file, line: line) {
            XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision, file: file, line: line)
        }
    }

    private func request(_ child: ManualCollectionSnapshot, parent: ManualCollectionSnapshot?, on store: TemporaryTaskStore) throws -> CollectionParentRequest {
        let original = try store.readCollectionRelations(child.reference.object, limit: 1, after: nil).assignment
        return .init(reference: ref(), child: child.reference, parent: parent?.reference,
            context: .init(expectedRevision: original.revision, newRevision: .fresh()))
    }

    private func recycle(_ value: ManualCollectionSnapshot, on store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        try confirmed(store.commitCollection(.init(reference: ref(), mutation: .delete(edit(value)))))
    }

    private func restore(_ value: ManualCollectionSnapshot, on store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        try confirmed(store.commitCollection(.init(reference: ref(), mutation: .restore(edit(value)))))
    }

    private func edit(_ value: ManualCollectionSnapshot) throws -> CollectionDeletion {
        try .init(object: value.reference.object, expectedRevision: value.reference.revision, newRevision: .fresh(), modifiedAt: DomainExamples.instant(200),
            effectiveAt: DomainExamples.instant(200))
    }

    private func rename(_ value: ManualCollectionSnapshot, on store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        let edited = try ManualCollectionSnapshot(reference: .init(object: value.reference.object, revision: .fresh()),
            title: value.title + " changed", createdAt: value.createdAt, modifiedAt: DomainExamples.instant(200), members: value.members)
        return try confirmed(store.commitCollection(.init(reference: ref(), mutation: .replace(edited, expectedRevision: value.reference.revision))))
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }

    private func confirmed<Value: Equatable & Sendable>(_ outcome: CommitOutcome<Value>) throws -> Value {
        switch outcome {
        case .committed(let result), .alreadyCommitted(let result): result.output
        case .noChange(let result): result.output
        default: throw TaskPersistenceError.corruptRecord
        }
    }
}

private extension TemporaryTaskStore {
    func createParentExample(_ index: Int) throws -> BookmarkSnapshot {
        let time = try DomainExamples.instant(100)
        let value = try BookmarkSnapshot(reference: .init(object: DomainExamples.numberedObject(index), revision: .fresh()),
            url: "https://example.test/member", title: "Stable member", notes: "Payload", createdAt: time, modifiedAt: time)
        let request = LocalBookmarkRequest(reference: .init(library: value.reference.object.library, invocation: .fresh(), request: .fresh()),
            mutation: .create(value))
        guard case .committed(let receipt) = try commitBookmark(request) else { throw TaskPersistenceError.corruptRecord }
        return receipt.output
    }
}

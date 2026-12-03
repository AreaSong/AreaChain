import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

extension TaskGroupPersistenceTests {
    func testNoChangeCannotBorrowLaterOccurrencesAtAnEarlierRequestOrdinal() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store)
        let first = try store.applyOccurrence(root.occurrence.reference, command: .complete,
            context: .init(expectedRevision: root.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(800))
        let old = try group(root, store, time: 1000)
        guard case .noChange = try store.commitTaskGroup(old, requiring: nil) else { return XCTFail("需要原无变化记录") }
        let opened = try store.applyOccurrence(root.occurrence.reference, command: .reopen,
            context: .init(expectedRevision: first.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(1100))
        _ = try store.applyOccurrence(root.occurrence.reference, command: .complete,
            context: .init(expectedRevision: opened.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(1200))
        let future = try group(root, store, time: 1300)
        guard case .noChange(let later) = try store.commitTaskGroup(future, requiring: nil) else { return XCTFail("需要后来有效的状态") }
        let illicit = TaskGroupRequest(reference: old.reference, snapshot: future.snapshot, proposal: old.proposal)
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET input=?,output=? WHERE library=? AND invocation=? AND request=?",
                arguments: [try TaskGroupCoding.encode(illicit), try TaskGroupCoding.encode(later.output)] + BookmarkOfflineRows.key(old.reference))
        }
        XCTAssertThrowsError(try store.resolveTaskGroup(old.reference))
        XCTAssertThrowsError(try store.readBusinessHistory())
    }

    func testDirectExecutionReadRejectsRootSubstitutionAndOtherMissingMemberIndex() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? other.close(); try? store.close() }
        let root = try seed(0, store), child = try seed(1, store), outsider = try seed(2, store)
        try link(child, parent: root, store)
        guard case .committed = try store.commitTaskGroup(group(root, store, time: 1000), requiring: nil) else {
            return XCTFail("需要原整组提交")
        }
        let restoration = try restore(.undo, store, at: 1100)
        let original = restoration.command, target = original.candidate
        let forged = TaskGroupHistoryCommand(reference: original.reference, direction: original.direction,
            candidate: .init(head: target.head, source: target.source, root: outsider.definition.reference.object, members: target.members),
            edits: original.edits, time: original.time)
        try replaceControl(forged, other)
        XCTAssertThrowsError(try store.queue.read { try store.occurrence(child.occurrence.reference, in: $0) })
        try replaceControl(original, other)
        XCTAssertEqual(try store.readOccurrence(child.occurrence.reference), restoration.output[1].occurrence)
        try other.queue.write { db in
            try db.execute(sql: "DELETE FROM task_group_history_members WHERE task=?",
                arguments: [root.definition.reference.object.object.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.queue.read { try store.occurrence(child.occurrence.reference, in: $0) })
        XCTAssertThrowsError(try store.readBusinessHistory())
    }

    func testNonUserInputCannotReplayCommittedGroupOrEncodeAsUser() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store)
        let request = try group(root, store, time: 1000)
        guard case .committed = try store.commitTaskGroup(request, requiring: nil) else { return XCTFail("需要真实回执") }
        let fact = request.proposal.fact
        let reuse = TaskGroupRequest(reference: request.reference, snapshot: request.snapshot,
            proposal: .init(edits: request.proposal.edits,
                            fact: .init(occurredAt: fact.occurredAt, recordedAt: fact.recordedAt, source: .imported)))
        XCTAssertThrowsError(try TaskGroupCoding.encode(reuse))
        XCTAssertEqual(try store.commitTaskGroup(reuse, requiring: nil), .rejected(.invalidInput))
    }

    func testPrimitiveCutoffAndObservedHeadCannotMoveGroupBeforeEligibleDefinition() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try TaskAggregateExamples.snapshot(0)
        let original = try TaskDefinition(reference: root.definition.reference, title: root.definition.title, kind: .repeating)
        try store.createTask(original, occurrence: root.occurrence)
        try store.createDocument(root.document)
        _ = try store.applyOccurrence(root.occurrence.reference, command: .complete,
            context: .init(expectedRevision: root.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(800))
        XCTAssertThrowsError(try group(root, store, time: 900))
        let eligible = try TaskDefinition(reference: .init(object: original.reference.object, revision: .fresh()),
            title: original.title, kind: .oneTime)
        try store.updateDefinition(eligible, expectedRevision: original.reference.revision)
        let observed = try group(root, store, time: 1000)
        guard case .noChange = try store.commitTaskGroup(observed, requiring: nil) else { return XCTFail("应当无变化") }
        try store.queue.write { db in
            try db.execute(sql: "UPDATE business_effects SET request_cutoff=1 WHERE kind='primitiveDefinition'")
        }
        XCTAssertThrowsError(try store.resolveTaskGroup(observed.reference))
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET observed_business_head=observed_business_head-1 WHERE kind='taskGroup'")
        }
        XCTAssertThrowsError(try store.resolveTaskGroup(observed.reference))
    }

    func testPrimitiveProofReplaysActualCreationAndLastTransition() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try TaskAggregateExamples.snapshot(0)
        try store.createTask(root.definition, occurrence: root.occurrence)
        try store.createDocument(root.document)
        let done = try store.applyOccurrence(root.occurrence.reference, command: .complete,
            context: .init(expectedRevision: root.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(800)).occurrence
        try replacePrimitivePayload(done, kind: "primitiveTask", store)
        XCTAssertThrowsError(try store.readBusinessHistory())
        try replacePrimitivePayload(root.occurrence, kind: "primitiveTask", store)
        XCTAssertEqual(try store.readOccurrence(root.occurrence.reference), done)
        let forged = try TaskOccurrence(restoring: .init(reference: done.reference, definitionRevision: done.definitionRevision,
            allowsSkipping: done.allowsSkipping, revision: done.revision,
            timing: .init(reminders: [DomainExamples.instant(999)]), state: done.state, facts: done.snapshot.facts))
        try replacePrimitivePayload(forged, kind: "primitiveOccurrence", store)
        XCTAssertThrowsError(try store.readBusinessHistory())
    }

    private func replacePrimitivePayload(_ occurrence: TaskOccurrence, kind: String, _ store: TemporaryTaskStore) throws {
        try store.queue.write { db in
            try db.execute(sql: "UPDATE business_effects SET primitive_occurrence=? WHERE kind=?",
                arguments: [try TaskGroupCoding.encodePrimitive(occurrence), kind])
        }
    }

    private func replaceControl(_ value: TaskGroupHistoryCommand, _ store: TemporaryTaskStore) throws {
        try store.queue.write { db in
            let key = BookmarkOfflineRows.key(value.reference)
            try db.execute(sql: "UPDATE requests SET input=? WHERE library=? AND invocation=? AND request=?",
                arguments: [try TaskGroupCoding.encode(value)] + key)
            try db.execute(sql: "UPDATE business_effects SET object=? WHERE library=? AND invocation=? AND request=?",
                arguments: [value.candidate.root.object.rawValue.uuidString] + key)
        }
    }
}

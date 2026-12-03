import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

extension TaskParentHistoryTests {
    func testParentSourceCannotPredateCreationEvenIfItsCurrentEndpointsAreValid() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store)
        _ = try move(child, to: root, store)
        try store.queue.write { db in
            try db.execute(sql: """
                UPDATE requests SET rowid=-2 WHERE rowid=2;
                UPDATE requests SET rowid=2 WHERE rowid=3;
                UPDATE requests SET rowid=3 WHERE rowid=-2;
                UPDATE business_effects SET ordinal=-2 WHERE ordinal=2;
                UPDATE business_effects SET ordinal=2 WHERE ordinal=3;
                UPDATE business_effects SET ordinal=3 WHERE ordinal=-2;
                """)
        }
        XCTAssertThrowsError(try store.readBusinessHistory()) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testParentSourceCannotPredateAnEndpointsBody() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try TaskAggregateExamples.snapshot(1)
        try store.createTask(child.definition, occurrence: child.occurrence)
        try store.createDocument(child.document)
        _ = try move(child, to: root, store)
        try store.queue.write { db in
            try db.execute(sql: """
                UPDATE business_effects SET ordinal=-3 WHERE ordinal=3;
                UPDATE business_effects SET ordinal=3 WHERE ordinal=4;
                UPDATE business_effects SET ordinal=4,request_cutoff=2 WHERE ordinal=-3;
                """)
        }
        XCTAssertThrowsError(try store.readBusinessHistory()) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testHistoryCannotBorrowAnotherOriginalEffectsCommit() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store), other = try seed(2, store)
        let first = try move(child, to: root, store)
        _ = try move(child, to: other, store)
        let undo = try apply(.undo, store)
        let original = undo.output.command, target = original.candidate
        let altered = TaskParentHistoryCommand(reference: original.reference, direction: original.direction,
            candidate: .init(head: target.head, source: target.source, sourceRequest: target.sourceRequest, sourceCommit: first.commit,
                assignment: target.assignment, destination: target.destination, childLifecycle: target.childLifecycle,
                parentLifecycle: target.parentLifecycle, destinationLifecycle: target.destinationLifecycle),
            newGraphRevision: original.newGraphRevision, time: original.time)
        XCTAssertEqual(try store.commitTaskParentHistory(altered), .rejected(.requestIdentityMismatch))
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET input=? WHERE kind='taskParentHistory'",
                arguments: [try TaskParentHistoryCoding.encode(altered)])
        }
        XCTAssertThrowsError(try store.readBusinessHistory())
    }

    func testGraphRevisionIssuedByUndoCannotBeReusedByEitherWriteRoute() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store), alternate = try seed(2, store)
        _ = try move(child, to: root, store)
        let undone = try apply(.undo, store).output.assignment
        let redone = try apply(.redo, store).output.assignment
        let history = try command(.undo, store)
        let reuse = TaskParentHistoryCommand(reference: history.reference, direction: history.direction,
            candidate: history.candidate, newGraphRevision: undone.revision, time: history.time)
        XCTAssertEqual(try store.commitTaskParentHistory(reuse), .rejected(.invalidInput))
        let ordinary = TaskParentRequest(reference: ref(), child: child.definition.reference.object,
            parent: alternate.definition.reference.object, context: .init(expectedRevision: redone.revision, newRevision: undone.revision))
        XCTAssertEqual(try store.commitTaskParent(ordinary), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveTaskParentHistory(reuse.reference))
        XCTAssertNil(try store.resolveTaskParent(ordinary.reference))
        XCTAssertEqual(try store.readTaskRelations(child.definition.reference.object, limit: 1).assignment, redone)
    }

    func testChangingHistoryDestinationToCreateCycleCannotPassOriginalEdgeProof() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store), leaf = try seed(2, store)
        _ = try move(leaf, to: child, store)
        let linked = try move(child, to: root, store)
        let undo = try command(.undo, store), target = undo.candidate
        let forged = TaskParentHistoryCommand(reference: undo.reference, direction: undo.direction,
            candidate: .init(head: target.head, source: target.source, sourceRequest: target.sourceRequest,
                sourceCommit: target.sourceCommit, assignment: target.assignment, destination: leaf.definition.reference.object,
                childLifecycle: target.childLifecycle, parentLifecycle: target.parentLifecycle, destinationLifecycle: nil),
            newGraphRevision: undo.newGraphRevision, time: undo.time)
        XCTAssertEqual(try store.commitTaskParentHistory(forged), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.readTaskRelations(child.definition.reference.object, limit: 1).assignment, linked.output)
        XCTAssertNil(try store.resolveTaskParentHistory(forged.reference))
    }

    func testNoChangeAssignmentKeepsTheSameRedoBranch() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store)
        _ = try move(child, to: root, store)
        let undone = try apply(.undo, store)
        let before = try store.readBusinessHistory()
        let noChange = TaskParentRequest(reference: ref(), child: child.definition.reference.object, parent: nil,
            context: .init(expectedRevision: undone.output.assignment.revision, newRevision: .fresh()))
        guard case .noChange(let receipt) = try store.commitTaskParent(noChange) else { return XCTFail("同边应只写回执") }
        XCTAssertEqual(try store.commitTaskParent(noChange), .noChange(receipt))
        XCTAssertEqual(try store.resolveTaskParent(noChange.reference), .noChange(receipt))
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertEqual(try apply(.redo, store).output.assignment.parent, root.definition.reference.object)
    }

    func testNoChangeCannotReserveARequestBeforeTheEndpointWasCreated() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try seed(0, store)
        let child = try seed(1, store)
        let unchanged = try noChange(child, in: store)
        try store.queue.write { db in
            try db.execute(sql: """
                UPDATE requests SET rowid=-2 WHERE rowid=2;
                UPDATE requests SET rowid=2,observed_business_head=1 WHERE rowid=3;
                UPDATE requests SET rowid=3 WHERE rowid=-2;
                """)
        }
        XCTAssertThrowsError(try store.resolveTaskParent(unchanged.reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testNoChangeHeadAndPrimitivePrefixMustAgree() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try seed(0, store)
        let child = try TaskAggregateExamples.snapshot(1)
        try store.createTask(child.definition, occurrence: child.occurrence)
        try store.createDocument(child.document)
        let unchanged = try noChange(child, in: store)
        try store.queue.write { db in
            try db.execute(sql: "UPDATE business_effects SET request_cutoff=2 WHERE kind='primitiveDocumentCreate'")
        }
        XCTAssertThrowsError(try store.resolveTaskParent(unchanged.reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    private func noChange(_ child: TaskAggregateSnapshot, in store: TemporaryTaskStore) throws -> TaskParentRequest {
        let parent = try store.readTaskRelations(child.definition.reference.object, limit: 1).assignment
        let request = TaskParentRequest(reference: ref(), child: parent.child, parent: nil,
            context: .init(expectedRevision: parent.revision, newRevision: .fresh()))
        guard case .noChange = try store.commitTaskParent(request) else { throw TaskPersistenceError.unavailable }
        return request
    }

    func testOCRBindingsReserveOrdinaryRelationshipAndHistoryIdentities() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let root = try seed(0, store), child = try seed(1, store)
        let corrected = try correctedJob(store)
        let initial = try store.readTaskRelations(child.definition.reference.object, limit: 1).assignment
        let claim = TaskParentRequest(reference: ref(), child: initial.child, parent: root.definition.reference.object,
            context: .init(expectedRevision: initial.revision, newRevision: .fresh()))
        let task = TaskAggregateExamples.request(.create(try TaskAggregateExamples.snapshot(4)), reference: claim.reference)
        let bound = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(corrected, edit: .bindTarget(.task(task)))))
        let before = try store.readBusinessHistory()
        XCTAssertNil(try store.resolveTaskParent(claim.reference))
        XCTAssertEqual(try store.commitTaskParent(claim), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertEqual(try store.readTaskRelations(initial.child, limit: 1).assignment, initial)

        let linked = try move(child, to: root, store)
        let undo = try command(.undo, store)
        let at = try DomainExamples.instant(2100)
        let metadata = try RecordMetadata(reference: .init(object: DomainExamples.numberedObject(8), revision: .fresh()), title: nil,
            day: .init(year: 2026, month: 11, day: 15), createdAt: at, modifiedAt: at)
        let record = try OCRRecordPreparation.newRecord(job: bound, request: undo.reference, metadata: metadata,
            documentRevision: .fresh(), sectionTitles: ["Synthetic"])
        _ = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(bound, edit: .bindTarget(.record(record)))))
        let beforeUndo = try store.readBusinessHistory()
        XCTAssertNil(try store.resolveTaskParentHistory(undo.reference))
        XCTAssertEqual(try store.commitTaskParentHistory(undo), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readBusinessHistory(), beforeUndo)
        XCTAssertEqual(try store.readTaskRelations(initial.child, limit: 1).assignment, linked.output)
    }

    private func correctedJob(_ store: TemporaryTaskStore) throws -> OCRJobSnapshot {
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let read = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        return try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(read,
            edit: .revisePage(ordinal: 0, text: "Corrected synthetic text"))))
    }
}

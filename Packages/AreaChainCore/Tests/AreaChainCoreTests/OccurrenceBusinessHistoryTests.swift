import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class OccurrenceBusinessHistoryTests: XCTestCase {
    func testCompleteAndReopenRestoreEveryPreviouslyAcceptedStateWithNewFacts() throws {
        let examples: [(OccurrenceCommand?, OccurrenceCommand, OccurrenceState)] = [(nil, .complete, .pending),
            (.start, .complete, .inProgress), (.complete, .reopen, .completed), (.skip, .reopen, .skipped), (.cancel, .reopen, .cancelled)]
        for (preparation, action, originalState) in examples {
            let fixture = try TaskStoreExamples(), store = try fixture.open()
            defer { try? store.close() }
            let item = try seed(1, in: store)
            if let preparation {
                _ = try store.applyOccurrence(item.occurrence.reference, command: preparation,
                    context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()), fact: time(100, occurred: .unknown))
            }
            let original = try XCTUnwrap(store.readTask(item.occurrence.reference))
            XCTAssertEqual(original.occurrence.state, originalState)
            let request = try state(action, from: original, occurred: .unknown)
            let committed = try TaskAggregateExamples.output(store.commit(request))
            let undo = try command(.undo, in: store)
            let undone = try apply(undo, in: store)
            let redo = try command(.redo, in: store)
            let redone = try apply(redo, in: store)
            XCTAssertEqual(undone.occurrence.effectiveState, original.occurrence.effectiveState)
            XCTAssertEqual(redone.occurrence.effectiveState, committed.occurrence.effectiveState)
            XCTAssertEqual([committed, undone, redone].first(where: { $0.occurrence.state == .completed })?.occurrence.effectiveState.completion?.occurredAt,
                action == .complete || preparation == .complete ? .unknown : nil)
            XCTAssertEqual(Array(redone.occurrence.facts.dropLast(2)), committed.occurrence.facts)
            XCTAssertEqual(redone.occurrence.facts.suffix(2).compactMap { $0.restoration?.original }, [request.reference, request.reference])
            XCTAssertEqual(redone.occurrence.facts.suffix(2).map(\.time.recordedAt), [undo.time, redo.time])
            XCTAssertEqual(Set([original, committed, undone, redone].map(\.occurrence.revision)).count, 4)
            if action == .complete {
                let restored = try apply(command(.undo, in: store), in: store)
                let ordinary = try TaskAggregateExamples.output(store.commit(state(.complete, from: restored,
                    occurred: .known(DomainExamples.instant(500)))))
                XCTAssertEqual(ordinary.occurrence.effectiveState.completion?.occurredAt, .known(try DomainExamples.instant(500)))
                XCTAssertNil(ordinary.occurrence.facts.last?.restoration)
            }
        }
    }

    func testInterleavedHistoryReopensAndKeepsDefinitionBodyTimingAndChild() throws {
        let fixture = try TaskStoreExamples(), original = try fixture.open()
        let parent = try seed(1, in: original), child = try seed(2, in: original)
        let graph = try original.readTaskRelations(child.definition.reference.object, limit: 1, after: nil).assignment
        _ = try original.commitTaskParent(.init(reference: ref(), child: child.definition.reference.object, parent: parent.definition.reference.object,
            context: .init(expectedRevision: graph.revision, newRevision: .fresh())))
        let at = try DomainExamples.instant(200), object = DomainExamples.numberedObject(3)
        let a = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()), title: "A", createdAt: at, modifiedAt: at, members: [])
        _ = try original.commitCollection(.init(reference: ref(), mutation: .create(a)))
        let first = try state(.complete, from: parent, occurred: .known(at), guarded: true)
        let completed = try TaskAggregateExamples.output(original.commit(first))
        let b = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()), title: "B", createdAt: at, modifiedAt: at, members: [])
        _ = try original.commitCollection(.init(reference: ref(), mutation: .replace(b, expectedRevision: a.reference.revision)))
        let reopen = try state(.reopen, from: completed, occurred: .known(DomainExamples.instant(250)))
        let opened = try TaskAggregateExamples.output(original.commit(reopen))
        try original.close()
        let store = try fixture.open(); defer { try? store.close() }
        let undoReopen = try command(.undo, in: store)
        let restored = try apply(undoReopen, in: store)
        XCTAssertEqual(restored.occurrence.effectiveState.completion, completed.occurrence.effectiveState.completion)
        try renameHistory(.undo, expected: "A", in: store)
        let pending = try apply(command(.undo, in: store), in: store)
        XCTAssertEqual(pending.occurrence.effectiveState, parent.occurrence.effectiveState)
        let redone = try apply(command(.redo, in: store), in: store)
        XCTAssertEqual(redone.occurrence.effectiveState.completion?.occurredAt, .known(at))
        try renameHistory(.redo, expected: "B", in: store)
        let current = try apply(command(.redo, in: store), in: store)
        XCTAssertEqual(current.occurrence.state, .pending)
        XCTAssertEqual(current.definition, parent.definition)
        XCTAssertEqual(current.document, parent.document)
        XCTAssertEqual(current.occurrence.timing, parent.occurrence.timing)
        XCTAssertEqual(Array(current.occurrence.facts.prefix(2)), opened.occurrence.facts)
        XCTAssertEqual(try store.readTask(child.occurrence.reference), child)
        XCTAssertEqual(try store.readTaskRelations(child.definition.reference.object, limit: 1, after: nil).parent, parent.definition)
        guard case .alreadyCommitted(let originalReceipt)? = try store.resolve(first.reference) else { return XCTFail("Expected original completion") }
        XCTAssertEqual(originalReceipt.output, completed)
        XCTAssertEqual(try store.commit(first), .alreadyCommitted(originalReceipt))
        let historical = try store.resolveBusinessHistory(undoReopen.reference)
        XCTAssertEqual(try store.commitBusinessHistory(undoReopen), historical)
        XCTAssertEqual(try store.resolve(undoReopen.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readOccurrence(parent.occurrence.reference), current.occurrence)
    }

    func testAnotherConnectionReturningToTheSameStateStillInvalidatesThePreparedRequest() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), other = try fixture.open()
        defer { try? first.close(); try? other.close() }
        let pending = try seed(1, in: first), occurred = try FactTime.known(DomainExamples.instant(200))
        let completed = try TaskAggregateExamples.output(first.commit(state(.complete, from: pending, occurred: occurred)))
        let stale = try command(.undo, in: first)
        let opened = try TaskAggregateExamples.output(other.commit(state(.reopen, from: completed, occurred: occurred)))
        let returned = try TaskAggregateExamples.output(other.commit(state(.complete, from: opened, occurred: occurred)))
        XCTAssertEqual(completed.occurrence.effectiveState, returned.occurrence.effectiveState)
        XCTAssertNotEqual(completed.occurrence.revision, returned.occurrence.revision)
        XCTAssertEqual(try first.commitBusinessHistory(stale), .rejected(.expectedStateMismatch))
        XCTAssertNil(try first.resolveBusinessHistory(stale.reference))
        XCTAssertEqual(try first.readTask(pending.occurrence.reference), returned)
    }

    func testScopedReadRejectsChangedRestorationTimeOrOriginalEffect() throws {
        for column in ["occurred", "source"] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let item = try seed(1, in: store)
            _ = try store.commit(state(.complete, from: item, occurred: .unknown))
            let restored = try apply(command(.undo, in: store), in: store)
            XCTAssertEqual(try store.readOccurrence(item.occurrence.reference), restored.occurrence)
            try store.queue.write { db in
                if column == "occurred" { try db.execute(sql: "UPDATE business_effects SET occurred=occurred+1 WHERE kind='undo'") }
                else { try db.execute(sql: "UPDATE business_effects SET source=source-1 WHERE kind='undo'") }
            }
            XCTAssertThrowsError(try store.readOccurrence(item.occurrence.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        }
    }

    func testOCRCannotBindCommittedOrUnsubmittedHistoryRestoration() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let recognized = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        let item = try seed(1, in: store)
        _ = try store.commit(state(.complete, from: item, occurred: .unknown))
        let undo = try command(.undo, in: store)
        let restored = try apply(undo, in: store)
        let record = try store.queue.read { db in try TaskRequestRecord.read(undo.reference, in: db, scope: DomainExamples.scope) }
        let original = try XCTUnwrap(record?.request)
        let unsubmitted = LocalTaskRequest(reference: ref(), mutation: original.mutation)
        let before = try store.readBusinessHistory()
        for target in [original, unsubmitted] {
            let binding = OCRStoreExamples.change(recognized, edit: .bindTarget(.task(target)))
            XCTAssertEqual(try store.commitOCR(binding), .rejected(.invalidInput))
            XCTAssertNil(try store.resolveOCR(binding.reference))
        }
        XCTAssertNil(try store.resolve(unsubmitted.reference))
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), recognized)
        XCTAssertEqual(try store.readTask(item.occurrence.reference), restored)
    }

    func testOrdinaryInputsCannotForgeAndRawRestorationNeedsACommittedProof() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), writer = try fixture.open()
        defer { try? store.close(); try? writer.close() }
        let start = try seed(1, in: store)
        let first = try state(.complete, from: start, occurred: .known(DomainExamples.instant(200)))
        let complete = try TaskAggregateExamples.output(store.commit(first)), stale = try command(.undo, in: store)
        let editContext = OccurrenceEditContext(expectedRevision: complete.occurrence.revision, newRevision: stale.newRevision)
        let restoration = OccurrenceHistoryRestoration(original: first.reference, expected: complete.occurrence.effectiveState,
            restored: start.occurrence.effectiveState)
        let forged = TaskAggregateHistoryEdit(reference: complete.occurrence.reference, context: editContext, restoration: restoration, time: stale.time)
        XCTAssertEqual(try store.commit(.init(reference: stale.reference, mutation: .stateHistory(forged))), .rejected(.invalidInput))
        XCTAssertThrowsError(try store.applyOccurrence(forged.reference, command: .historyRestore, context: editContext, fact: time(500)))
        XCTAssertNil(try store.resolveBusinessHistory(stale.reference))
        _ = try writer.applyOccurrence(forged.reference, command: .reopen, context: editContext, fact: time(510))
        XCTAssertEqual(try store.commitBusinessHistory(stale), .rejected(.expectedStateMismatch))
        guard case .blocked(let event) = try store.readBusinessHistory().undo else { return XCTFail("Expected explicit primitive barrier") }
        XCTAssertEqual(event.occurrence, forged.reference)

        let original = complete.occurrence.snapshot
        let actionTime = try time(500, occurred: .known(DomainExamples.instant(500)))
        let injected = try TaskOccurrence(restoring: .init(reference: original.reference, definitionRevision: original.definitionRevision,
            allowsSkipping: original.allowsSkipping, revision: editContext.newRevision, timing: original.timing, state: .pending,
            facts: original.facts + [.init(command: .historyRestore, time: actionTime, restoration: restoration)]))
        let bytes = try TaskSnapshotCoding.encode(injected)
        XCTAssertThrowsError(try TaskSnapshotCoding.occurrence(from: bytes))
        try writer.queue.write { db in try db.execute(sql: "UPDATE occurrences SET payload=? WHERE task=?",
            arguments: [bytes, forged.reference.task.object.rawValue.uuidString]) }
        XCTAssertThrowsError(try store.readOccurrence(forged.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    private func seed(_ index: Int, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let base = try TaskAggregateExamples.snapshot(index), at = try DomainExamples.instant(200)
        let zone = try PlanningTimeZone("UTC")
        let timing = try OccurrenceTiming(plan: .point(.init(instant: at, timeZone: zone)), deadline: .instant(DomainExamples.instant(300)),
            reminders: [DomainExamples.instant(150)])
        let def = try TaskDefinition(reference: base.definition.reference, title: base.definition.title, kind: .oneTime, allowsSkipping: true)
        let occurrence = try TaskOccurrence(definition: def, id: base.occurrence.reference.occurrence, revision: .fresh(), timing: timing)
        let value = try TaskAggregateSnapshot(definition: def, occurrence: occurrence, document: base.document)
        return try TaskAggregateExamples.output(store.commit(.init(reference: ref(), mutation: .create(value))))
    }

    private func state(_ action: OccurrenceCommand, from base: TaskAggregateSnapshot, occurred: FactTime, guarded: Bool = false) throws -> LocalTaskRequest {
        let target: TaskCompletionTargetRevision? = guarded ? .init(definition: base.definition.reference.revision, document: base.document.revision) : nil
        return try .init(reference: ref(), mutation: .state(.init(reference: base.occurrence.reference, command: action,
            context: .init(expectedRevision: base.occurrence.revision, newRevision: .fresh()), fact: time(250, occurred: occurred), completionTarget: target)))
    }

    private func command(_ direction: BusinessHistoryDirection, in store: TemporaryTaskStore) throws -> BusinessHistoryCommand {
        let history = try store.readBusinessHistory()
        guard case .ready(let candidate) = history.availability(direction) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: ref(), direction: direction, candidate: candidate, newRevision: .fresh(),
            time: DomainExamples.instant(700 + Double(history.total)))
    }

    private func apply(_ command: BusinessHistoryCommand, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        guard case .committed(let receipt) = try store.commitBusinessHistory(command), case .occurrence(let task) = receipt.output.output else {
            throw TaskPersistenceError.corruptRecord
        }
        return task
    }

    private func renameHistory(_ direction: BusinessHistoryDirection, expected: String, in store: TemporaryTaskStore) throws {
        guard case .committed(let receipt) = try store.commitBusinessHistory(command(direction, in: store)),
              case .collection(let value) = receipt.output.output else { return XCTFail("Expected collection effect") }
        XCTAssertEqual(value.title, expected)
    }

    private func time(_ value: Double, occurred: FactTime = .unknown) throws -> OccurrenceFactInput {
        try .init(occurredAt: occurred, recordedAt: DomainExamples.instant(value), source: .user)
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}

import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskPriorityTests: XCTestCase {
    func testAllPriorityCombinationsCreateAndReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let expected: [(TaskPriority, Bool, Bool)] = [
            (.importantAndUrgent, true, true), (.important, true, false), (.urgent, false, true), (.unmarked, false, false)
        ]
        var originals: [TaskAggregateSnapshot] = []
        for (priority, important, urgent) in expected {
            XCTAssertEqual(TaskPriority(isImportant: important, isUrgent: urgent), priority)
            XCTAssertEqual(priority.isImportant, important); XCTAssertEqual(priority.isUrgent, urgent)
            originals.append(try create(priority, index: originals.count + 100, in: store))
        }
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        for value in originals {
            XCTAssertEqual(try reopened.readTask(value.occurrence.reference), value)
        }
    }

    func testTitleBodyStateAndPriorityHistoryKeepEachOthersFields() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let initial = try create(.important, index: 100, in: store)
        let priority = try output(store.commit(priorityRequest(initial, .urgent)))
        XCTAssertEqual(priority.document, initial.document)
        XCTAssertEqual(priority.occurrence, initial.occurrence)
        let edited = try output(store.commit(request(TaskAggregateExamples.edit(priority, title: "Edited", body: "Edited body"))))
        XCTAssertEqual(edited.definition.priority, .urgent)
        let completed = try output(store.commit(request(TaskAggregateExamples.state(edited, command: .complete))))
        let reopened = try output(store.commit(request(TaskAggregateExamples.state(completed, command: .reopen))))
        XCTAssertEqual(reopened.definition.priority, .urgent)
        _ = try apply(.undo, store)
        _ = try apply(.undo, store)
        let originalText = try apply(.undo, store)
        let restored = try apply(.undo, store)
        XCTAssertEqual(restored.definition.priority, .important)
        XCTAssertEqual(restored.definition.title, initial.definition.title)
        XCTAssertEqual(restored.document, originalText.document)
        XCTAssertEqual(restored.occurrence, originalText.occurrence)
        XCTAssertEqual(Array(restored.occurrence.facts.prefix(reopened.occurrence.facts.count)), reopened.occurrence.facts)
        let redone = try apply(.redo, store)
        XCTAssertEqual(redone.definition.priority, .urgent)
        XCTAssertEqual(redone.occurrence, restored.occurrence)
        XCTAssertEqual(redone.document, restored.document)
        let redoneText = try apply(.redo, store)
        XCTAssertEqual(redoneText.definition.priority, .urgent)
        XCTAssertEqual(redoneText.document.blocks, edited.document.blocks)
        _ = try apply(.redo, store)
        XCTAssertEqual(try apply(.redo, store).occurrence.state, .pending)
    }

    func testUpdatingOneOfTwoExecutionsKeepsTheOtherProvenHistory() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let a = try create(.unmarked, index: 100, in: store)
        let b = try addOccurrence(of: a, in: store)
        let second = try store.readTarget(.occurrence(b.reference))
        let completed = try output(store.commit(request(TaskAggregateExamples.state(second, command: .complete))))
        _ = try output(store.commit(priorityRequest(a, .importantAndUrgent)))
        _ = try apply(.undo, store)
        XCTAssertEqual(try store.readTask(b.reference)?.occurrence, completed.occurrence)
        let undoneB = try apply(.undo, store)
        XCTAssertEqual(undoneB.occurrence.reference, b.reference)
        XCTAssertEqual(undoneB.occurrence.state, .pending)
        let redoneB = try apply(.redo, store)
        XCTAssertEqual(redoneB.occurrence.state, .completed)
        _ = try apply(.redo, store)
        let latest = try XCTUnwrap(store.readTask(b.reference))
        XCTAssertEqual(latest.definition.priority, .importantAndUrgent)
        XCTAssertEqual(latest.occurrence, redoneB.occurrence)
        XCTAssertEqual(latest.document, a.document)
    }

    func testSharedTitleAndBodyHistoryDoNotLoseTheOtherExecutionsPriorityEdit() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let a = try create(.unmarked, index: 100, in: store)
        let b = try addOccurrence(of: a, in: store)
        let currentB = try store.readTarget(.occurrence(b.reference))
        _ = try output(store.commit(priorityRequest(currentB, .urgent)))
        let currentA = try store.readTarget(.occurrence(a.occurrence.reference))
        let changed = try output(store.commit(request(TaskAggregateExamples.edit(currentA, title: "Changed", body: "Changed body"))))
        let originalText = try apply(.undo, store)
        XCTAssertEqual(originalText.definition.priority, .urgent)
        let originalPriority = try apply(.undo, store)
        XCTAssertEqual(originalPriority.occurrence, b)
        XCTAssertEqual(originalPriority.definition.priority, .unmarked)
        XCTAssertEqual(originalPriority.document, originalText.document)
        _ = try apply(.redo, store)
        _ = try apply(.redo, store)
        let latest = try store.readTarget(.occurrence(b.reference))
        XCTAssertEqual(latest.definition.priority, .urgent)
        XCTAssertEqual(latest.definition.title, changed.definition.title)
        XCTAssertEqual(latest.document.blocks, changed.document.blocks)
        XCTAssertEqual(latest.occurrence, b)
    }

    func testCASNoChangeExactReplayAndHistoryCannotBeWrittenThroughOrdinaryRequest() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let initial = try create(.unmarked, index: 100, in: first)
        let intent = priorityRequest(initial, .important)
        let saved = try output(first.commit(intent))
        XCTAssertEqual(try output(second.commit(intent)), saved)
        XCTAssertEqual(try second.commit(priorityRequest(initial, .urgent)), .rejected(.expectedStateMismatch))
        let wrong = LocalTaskRequest(reference: intent.reference, mutation: priorityRequest(initial, .urgent).mutation)
        XCTAssertEqual(try second.commit(wrong), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try second.resolveTag(intent.reference), .rejected(.requestIdentityMismatch))
        guard case .noChange = try first.commit(priorityRequest(saved, .important)) else { return XCTFail("Expected a no-change receipt") }
        let forged = request(.priorityHistory(.init(reference: saved.occurrence.reference,
            expectedDefinition: saved.definition.reference.revision, newDefinition: .fresh(), priority: .unmarked)))
        XCTAssertEqual(try first.commit(forged), .rejected(.invalidInput))
        XCTAssertEqual(try first.readBusinessHistory().events.map(\.kind), [.taskPriority, .task])
        let staleUndo = try command(.undo, first)
        _ = try output(second.commit(priorityRequest(saved, .urgent)))
        XCTAssertEqual(try first.commitBusinessHistory(staleUndo), .rejected(.expectedStateMismatch))
    }

    private func create(_ priority: TaskPriority, index: Int, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let original = try TaskAggregateExamples.snapshot(index)
        let definition = try TaskDefinition(reference: original.definition.reference, title: original.definition.title, kind: .oneTime, priority: priority)
        let snapshot = try TaskAggregateSnapshot(definition: definition, occurrence: original.occurrence, document: original.document)
        return try output(store.commit(request(.create(snapshot))))
    }

    private func request(_ mutation: LocalTaskMutation) -> LocalTaskRequest { TaskAggregateExamples.request(mutation) }

    private func addOccurrence(of task: TaskAggregateSnapshot, in store: TemporaryTaskStore) throws -> TaskOccurrence {
        let value = try TaskOccurrence(definition: task.definition, id: .fresh(), revision: .fresh())
        try store.queue.write { db in
            let object = value.reference.task
            try db.execute(sql: "INSERT INTO occurrences(library,task,occurrence,revision,payload) VALUES (?,?,?,?,?)",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, value.reference.occurrence.rawValue.uuidString,
                    value.revision.rawValue.uuidString, TaskSnapshotCoding.encode(value)])
            try OccurrenceRevisionHistory.reserve(value, in: db)
        }
        return value
    }

    private func priorityRequest(_ value: TaskAggregateSnapshot, _ priority: TaskPriority) -> LocalTaskRequest {
        request(.priority(.init(reference: value.occurrence.reference,
            expectedDefinition: value.definition.reference.revision, newDefinition: .fresh(), priority: priority)))
    }

    private func output(_ outcome: CommitOutcome<TaskAggregateSnapshot>) throws -> TaskAggregateSnapshot {
        try TaskAggregateExamples.output(outcome)
    }

    private func command(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore) throws -> BusinessHistoryCommand {
        let history = try store.readBusinessHistory()
        guard case .ready(let candidate) = history.availability(direction) else { throw TaskPersistenceError.staleRevision }
        return try .init(reference: .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()),
            direction: direction, candidate: candidate, newRevision: .fresh(),
            newContentRevision: candidate.current.document == nil ? nil : .fresh(), time: DomainExamples.instant(900))
    }

    private func apply(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        guard case .committed(let receipt) = try store.commitBusinessHistory(command(direction, store)) else { throw TaskPersistenceError.staleRevision }
        switch receipt.output.output {
        case .taskPriority(let task), .occurrence(let task), .taskDescription(let task): return task
        default: throw TaskPersistenceError.corruptRecord
        }
    }
}

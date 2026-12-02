import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import LocalData
import XCTest

final class TaskListFilterTests: XCTestCase {
    func testDirectTagVersionRejectsABAAndQualifiedCommitStillReplaysItsOriginalReceipt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), external = try fixture.open()
        defer { try? store.close(); try? external.close() }
        let item = try seed(1, in: store), other = try seed(2, in: store), tag = try createTag(in: store)
        let member = TagMemberRef(object: item.occurrence.reference.task, kind: .task)
        let firstEdge = try link(tag, member: member, in: store)
        let query = FilteredTaskListQuery(filter: .init(tags: .direct(tag.reference.object)))
        let page = try store.listFilteredTasks(query, limit: 1, after: nil, cancellation: .init())
        XCTAssertEqual(page.items, [item])
        let cursor = try XCTUnwrap(page.next)
        let ticket = TaskListFilterSelection(reference: item.occurrence.reference, evidence: page.evidence)
        let request = try finish(item.occurrence.reference, revision: item.occurrence.revision)
        try store.verifyTaskListFilter(ticket.evidence)
        let detached = try link(tag, member: member, prior: firstEdge, linked: false, in: external)
        _ = try link(tag, member: member, prior: detached, in: external)
        let history = try store.readBusinessHistory()
        XCTAssertThrowsError(try store.listFilteredTasks(query, limit: 1, after: cursor, cancellation: .init()))
        XCTAssertEqual(try store.commit(request, requiring: ticket), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolve(request.reference))
        XCTAssertEqual(try store.readTask(item.occurrence.reference), item)
        XCTAssertEqual(try store.readBusinessHistory(), history)
        let foreign = try finish(other.occurrence.reference, revision: other.occurrence.revision)
        XCTAssertEqual(try store.commit(foreign, requiring: ticket), .rejected(.invalidInput))

        let fresh = try store.listFilteredTasks(query, limit: 1, after: nil, cancellation: .init())
        let current = TaskListFilterSelection(reference: ticket.reference, evidence: fresh.evidence)
        guard case .committed(let receipt) = try store.commit(request, requiring: current) else { return XCTFail("Expected commit") }
        XCTAssertEqual(try store.commit(request, requiring: current), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.resolve(request.reference), .alreadyCommitted(receipt))
        let wrongPayload = try finish(item.occurrence.reference, revision: receipt.output.occurrence.revision, identity: request.reference)
        XCTAssertEqual(try store.commit(wrongPayload, requiring: current), .rejected(.requestIdentityMismatch))
        let done = try store.listFilteredTasks(query, limit: 1, after: nil, cancellation: .init())
        let existing = TaskListFilterSelection(reference: ticket.reference, evidence: done.evidence)
        let unchanged = try finish(ticket.reference, revision: receipt.output.occurrence.revision)
        guard case .noChange(let noChange) = try store.commit(unchanged, requiring: existing) else { return XCTFail("Expected no change") }
        XCTAssertEqual(try store.commit(unchanged, requiring: existing), .noChange(noChange))
        let retire = TagLifecycleEdit(expected: tag.reference, newRevision: .fresh(), isRecycled: true,
            effectiveAt: try instant("2026-01-01T13:00:00Z"))
        guard case .committed = try external.commitTag(.init(reference: identity(), mutation: .lifecycle(retire)))
        else { return XCTFail("Expected a recycled tag") }
        XCTAssertThrowsError(try store.listFilteredTasks(query, limit: 10, after: nil, cancellation: .init())) {
            XCTAssertEqual($0 as? ContentSearchError, .unavailableTag)
        }
        let untagged = try store.listFilteredTasks(.init(filter: .init(tags: .untagged)), limit: 10, after: nil, cancellation: .init())
        XCTAssertEqual(Set(untagged.items.map(\.occurrence.reference)), [item.occurrence.reference, other.occurrence.reference])
    }

    func testOneDefinitionUsesSharedTagAndPriorityButOnlySavedReminderMatchesItsOccurrence() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), external = try fixture.open()
        defer { try? store.close(); try? external.close() }
        let object = try repeatTask(in: store), tag = try createTag(in: store)
        let member = TagMemberRef(object: object, kind: .task)
        let edge = try link(tag, member: member, in: store)
        let range = try OccurrencePlanRange(dates: .init(start: day(2), endExclusive: day(4)), zone: .init("UTC"))
        let initial = try store.listTaskPlans(in: range, limit: 10)
        guard case .derived(_, let first)? = initial.items.first else { return XCTFail("Expected a virtual execution") }
        let reminder = try instant("2026-01-02T08:00:00Z")
        let edit = LocalTaskRequest(reference: identity(), mutation: .reminders(.init(reference: first.reference,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), reminders: [reminder], recurrenceTarget: first)))
        _ = try TaskAggregateExamples.output(store.commit(edit))
        let selected = TaskListFilter(tags: .direct(tag.reference.object), priority: .p1, reminders: .set)
        let saved = try store.listTaskPlans(in: range, filter: selected, limit: 10, after: nil, cancellation: .init())
        XCTAssertEqual(saved.items.map(\.reference), [first.reference])
        let future = try TaskAttentionQuery(lane: .upcoming, observedAt: instant("2026-01-01T12:00:00Z"), zone: .init("UTC"))
        let unsaved = TaskListFilter(tags: selected.tags, priority: .p1, reminders: .unset)
        let soon = try store.listTaskAttention(future, filter: unsaved, limit: 10, after: nil, cancellation: .init())
        XCTAssertEqual(soon.rows.count, 1)
        guard case .derived(_, let second) = try XCTUnwrap(soon.rows.first?.item) else { return XCTFail("Expected other virtual execution") }
        XCTAssertNotEqual(second.reference, first.reference)
        XCTAssertEqual(second.reference.task, first.reference.task)
        XCTAssertTrue(try store.listFilteredTasks(.init(filter: unsaved), limit: 10, after: nil, cancellation: .init()).items.isEmpty)
        let ticket = TaskListFilterSelection(reference: second.reference, evidence: try XCTUnwrap(soon.filterEvidence))
        let request = try finish(second.reference, revision: .fresh(), selection: second)
        let unlinked = try link(tag, member: member, prior: edge, linked: false, in: external)
        _ = try link(tag, member: member, prior: unlinked, in: external)
        let history = try store.readBusinessHistory()
        XCTAssertEqual(try store.commit(request, requiring: ticket), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.readTask(second.reference))
        XCTAssertNil(try store.resolve(request.reference))
        XCTAssertEqual(try store.readBusinessHistory(), history)

        let reread = try store.listTaskAttention(future, filter: unsaved, limit: 10, after: nil, cancellation: .init())
        let qualified = TaskListFilterSelection(reference: second.reference, evidence: try XCTUnwrap(reread.filterEvidence))
        XCTAssertEqual(try TaskAggregateExamples.output(store.commit(request, requiring: qualified)).occurrence.state, .completed)
        XCTAssertEqual(try store.readTask(first.reference)?.occurrence.timing.reminders, [reminder])
    }

    func testEmptyBoundedPageContinuesAndCannotTakeADifferentFilterOrConnection() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        for index in 0..<512 { _ = try seed(index, in: store) }
        let query = FilteredTaskListQuery(filter: .init(reminders: .set))
        let page = try store.listFilteredTasks(query, limit: 10, after: nil, cancellation: .init())
        XCTAssertTrue(page.items.isEmpty)
        let next = try XCTUnwrap(page.next)
        XCTAssertThrowsError(try store.listFilteredTasks(.init(filter: .init(reminders: .unset)), limit: 10, after: next, cancellation: .init()))
        XCTAssertThrowsError(try other.listFilteredTasks(query, limit: 10, after: next, cancellation: .init()))
        let cancellation = ContentSearchCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try store.listFilteredTasks(query, limit: 10, after: next, cancellation: cancellation))
        XCTAssertNil(try store.listFilteredTasks(query, limit: 10, after: next, cancellation: .init()).next)
    }

    func testFilteredPriorityRechecksTagABAAndReplaysOnlyTheOriginalDefinitionRequest() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), external = try fixture.open()
        defer { try? store.close(); try? external.close() }
        let object = try repeatTask(in: store), tag = try createTag(in: store)
        let member = TagMemberRef(object: object, kind: .task)
        let edge = try link(tag, member: member, in: store)
        let filter = TaskListFilter(tags: .direct(tag.reference.object), priority: .p1, reminders: .unset)
        let before = try store.readTaskDefinitionContent(.definition(object))
        let (selected, ticket) = try derivedPriorityTicket(filter, in: store)
        let change = priorityChange(before)
        let wrongTitle = TaskDefinitionRequest(reference: change.reference, edit: .init(expected: change.edit.expected,
            newRevision: change.edit.newRevision, title: "Wrong title", priority: change.edit.priority,
            documentContext: change.edit.documentContext))
        let block = try ContentBlock(id: .fresh(), content: .paragraph("Wrong body"))
        let wrongBody = TaskDefinitionRequest(reference: change.reference, edit: .init(expected: change.edit.expected,
            newRevision: change.edit.newRevision, priority: change.edit.priority, documentContext: change.edit.documentContext,
            documentEdits: [.insert(block, before: nil)]))
        for wrong in [wrongTitle, wrongBody] {
            XCTAssertEqual(try store.commitTaskDefinitionPriority(wrong, requiring: ticket, derived: selected), .rejected(.invalidInput))
        }
        try store.verifyTaskListFilter(ticket.evidence)
        let disconnected = try link(tag, member: member, prior: edge, linked: false, in: external)
        _ = try link(tag, member: member, prior: disconnected, in: external)
        let history = try store.readBusinessHistory()
        XCTAssertEqual(try store.commitTaskDefinitionPriority(change, requiring: ticket, derived: selected),
                       .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveTaskDefinition(change.reference))
        XCTAssertEqual(try store.readBusinessHistory(), history)

        let (current, qualified) = try derivedPriorityTicket(filter, in: store)
        guard case .committed(let receipt) = try store.commitTaskDefinitionPriority(change, requiring: qualified, derived: current)
        else { return XCTFail("Expected one definition priority effect") }
        XCTAssertEqual(receipt.output, try before.applying(change.edit))
        XCTAssertEqual(receipt.output.document, before.document)
        XCTAssertNil(try store.readTask(selected.reference))
        XCTAssertEqual(try store.readBusinessHistory().total, history.total + 1)
        XCTAssertEqual(try store.resolveTaskDefinition(change.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.commitTaskDefinitionPriority(change, requiring: ticket, derived: selected), .alreadyCommitted(receipt))
        let otherPayload = TaskDefinitionRequest(reference: change.reference, edit: .init(expected: change.edit.expected,
            newRevision: change.edit.newRevision, priority: .urgent, documentContext: change.edit.documentContext))
        XCTAssertEqual(try store.commitTaskDefinitionPriority(otherPayload, requiring: qualified, derived: current),
                       .rejected(.requestIdentityMismatch))
    }

    func testFilteredPriorityRequiresEitherTheOriginalDerivedSlotOrAProtectedMatchingExecution() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let object = try repeatTask(in: store)
        let filter = TaskListFilter(priority: .p1, reminders: .unset)
        let (derived, _) = try derivedPriorityTicket(filter, in: store)
        let revision = ObjectRevision.fresh()
        let physical = try store.queue.write { db in try store.materializeRecurrence(derived, revision: revision, in: db) }
        XCTAssertFalse(physical.occurrence.isProtectedFromRecurrenceChanges)
        let (current, unprotected) = try derivedPriorityTicket(filter, in: store)
        XCTAssertEqual(current.basis, .unprotected(revision))
        let change = try priorityChange(store.readTaskDefinitionContent(.definition(object)))
        XCTAssertEqual(try store.commitTaskDefinitionPriority(change, requiring: unprotected, derived: nil),
                       .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveTaskDefinition(change.reference))
        let reminder = try instant("2026-01-02T08:00:00Z")
        let edit = LocalTaskRequest(reference: identity(), mutation: .reminders(.init(reference: current.reference,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), reminders: [reminder], recurrenceTarget: current)))
        let pinned = try TaskAggregateExamples.output(store.commit(edit))
        let range = try OccurrencePlanRange(dates: .init(start: day(2), endExclusive: day(4)), zone: .init("UTC"))
        let page = try store.listTaskPlans(in: range, filter: .init(priority: .p1, reminders: .set), limit: 10,
            after: nil, cancellation: .init())
        XCTAssertEqual(page.items.map(\.reference), [pinned.occurrence.reference])
        let correct = TaskListFilterSelection(reference: pinned.occurrence.reference, evidence: try XCTUnwrap(page.filterEvidence))
        let (other, _) = try derivedPriorityTicket(filter, in: store)
        let wrong = TaskListFilterSelection(reference: other.reference, evidence: correct.evidence)
        XCTAssertEqual(try store.commitTaskDefinitionPriority(change, requiring: wrong, derived: other), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.commitTaskDefinitionPriority(change, requiring: correct, derived: other), .rejected(.invalidInput))
        guard case .committed = try store.commitTaskDefinitionPriority(change, requiring: correct, derived: nil)
        else { return XCTFail("Expected priority change for the saved reminder") }
        XCTAssertEqual(try store.readTask(correct.reference)?.occurrence, pinned.occurrence)
        XCTAssertNil(try store.readTask(other.reference))
    }

    private func derivedPriorityTicket(_ filter: TaskListFilter, in store: TemporaryTaskStore) throws
        -> (TaskRecurrenceSelection, TaskListFilterSelection) {
        let range = try OccurrencePlanRange(dates: .init(start: day(2), endExclusive: day(4)), zone: .init("UTC"))
        let page = try store.listTaskPlans(in: range, filter: filter, limit: 10, after: nil, cancellation: .init())
        guard case .derived(_, let selected)? = page.items.first else { throw TaskPersistenceError.unavailable }
        return (selected, .init(reference: selected.reference, evidence: try XCTUnwrap(page.filterEvidence)))
    }

    private func priorityChange(_ baseline: TaskDefinitionContent) -> TaskDefinitionRequest {
        .init(reference: identity(), edit: .init(expected: baseline.definition.reference, newRevision: .fresh(),
            priority: .important, documentContext: .init(owner: baseline.document.owner,
                expectedRevision: baseline.document.revision, newRevision: .fresh())))
    }

    private func seed(_ index: Int, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let value = try TaskAggregateExamples.snapshot(index)
        return try TaskAggregateExamples.output(store.commit(.init(reference: identity(), mutation: .create(value))))
    }

    private func identity() -> CommitRequestRef {
        .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh())
    }

    private func createTag(in store: TemporaryTaskStore) throws -> LibraryTag {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let tag = try LibraryTag(reference: .init(object: object, revision: .fresh()), name: "Lab")
        guard case .committed(let receipt) = try store.commitTag(.init(reference: identity(), mutation: .create(tag))) else {
            throw TaskPersistenceError.unavailable
        }
        return receipt.output.tag
    }

    private func link(_ tag: LibraryTag, member: TagMemberRef, prior: TagMembership? = nil, linked: Bool = true,
                      in store: TemporaryTaskStore) throws -> TagMembership {
        let edge = TagMembership(tag: tag.reference.object, member: member, id: prior?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
        let edit = TagMembershipEdit(tag: tag.reference, expectedRevision: prior?.revision, proposed: edge)
        guard case .committed(let receipt) = try store.commitTag(.init(reference: identity(), mutation: .membership(edit))) else {
            throw TaskPersistenceError.unavailable
        }
        return try XCTUnwrap(receipt.output.membership)
    }

    private func repeatTask(in store: TemporaryTaskStore) throws -> ObjectRef {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Repeat",
            kind: .repeating, priority: .importantAndUrgent)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: day(2), pattern: .daily, timing: .allDay(dayCount: 1)), endExclusive: .civilDay(day(4)))
        let create = try TaskRecurrenceCreation(reference: identity(), input: .init(definition: definition, document: document, rule: rule))
        guard case .committed = try store.createRecurringTask(create) else { throw TaskPersistenceError.unavailable }
        return object
    }

    private func finish(_ ref: OccurrenceRef, revision: ObjectRevision, selection: TaskRecurrenceSelection? = nil,
                        identity supplied: CommitRequestRef? = nil) throws -> LocalTaskRequest {
        let fact = try OccurrenceFactInput(occurredAt: .unknown, recordedAt: instant("2026-01-01T12:00:00Z"), source: .imported)
        return .init(reference: supplied ?? identity(), mutation: .state(.init(reference: ref, command: .complete,
            context: .init(expectedRevision: revision, newRevision: .fresh()), fact: fact, recurrenceTarget: selection)))
    }

    private func day(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 1, day: day) }
    private func instant(_ text: String) throws -> Instant { try .init(XCTUnwrap(ISO8601DateFormatter().date(from: text))) }
}

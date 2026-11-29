import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskRecurrencePersistenceTests: XCTestCase {
    func testExplicitRemindersMakeOnePendingOccurrenceAndAnEmptyWriteLeavesNoRows() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        let created = try creation()
        let object = created.input.definition.reference.object
        _ = try committed(first.createRecurringTask(created))
        let head = try first.readRecurringTask(.definition(object))
        let query = try range(2, 2)
        let selected = try target(XCTUnwrap(first.listTaskPlans(in: query, limit: 20).items.first))
        let competitor = try target(XCTUnwrap(second.listTaskPlans(in: query, limit: 20).items.first))
        let before = try counts(first)
        try first.checkTaskRecurrenceSelection(selected)
        let empty = reminders([], for: selected)
        XCTAssertEqual(try first.commit(empty), .rejected(.invalidInput))
        XCTAssertNil(try first.resolve(empty.reference))
        XCTAssertEqual(try counts(first), before)
        XCTAssertNil(try first.readTask(selected.reference))
        let at = try time("2026-03-02T08:00:00Z")
        let request = reminders([at, at], for: selected)
        let receipt = try committed(first.commit(request)), occurrence = receipt.output.occurrence
        XCTAssertEqual(occurrence.reference, selected.reference)
        XCTAssertEqual(occurrence.timing, .init(plan: selected.slot.plan, reminders: [at, at]))
        XCTAssertEqual(occurrence.state, .pending)
        XCTAssertTrue(occurrence.facts.isEmpty)
        XCTAssertTrue(selected.matchesOrigin(of: occurrence))
        XCTAssertEqual(try first.readRecurringTask(.definition(object)), head)
        XCTAssertEqual(try second.commit(reminders([at], for: competitor)), .rejected(.expectedStateMismatch))
        XCTAssertThrowsError(try second.checkTaskRecurrenceSelection(competitor))
        XCTAssertEqual(try second.commit(request), .alreadyCommitted(receipt))
        XCTAssertEqual(try counts(second), [1, 1, 2, 2])
        try first.close(); try second.close()

        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.resolve(request.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try reopened.listTaskPlans(in: query, limit: 20).items, [.recorded(receipt.output)])
        guard case .blocked(let event) = try reopened.readBusinessHistory().undo else { return XCTFail("Expected a history barrier") }
        XCTAssertEqual(event.kind, .taskDerivedReminders)
        XCTAssertEqual(event.request, request.reference)
        XCTAssertEqual(event.reminders, [at, at])
        let forged = try BusinessHistoryCommand(reference: ref(), direction: .undo,
            candidate: .init(head: event.id, source: event.id, current: .taskReminders(.init(occurrence: selected.reference, revision: occurrence.revision))),
            newRevision: .fresh(), time: time("2026-03-02T10:00:00Z"))
        XCTAssertEqual(try reopened.commitBusinessHistory(forged), .rejected(.expectedStateMismatch))
        XCTAssertNil(try reopened.resolveBusinessHistory(forged.reference))
        XCTAssertEqual(try reopened.readTask(selected.reference), receipt.output)
        XCTAssertThrowsError(try reopened.readTarget(.definition(object))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition)
        }
        XCTAssertThrowsError(try reopened.readTarget(.name(created.input.definition.title))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition)
        }
    }

    func testSharedContentCanBeEditedAndReplayedBeforeOrAfterAnExecutionExists() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let creation = try creation()
        _ = try committed(store.createRecurringTask(creation))
        let object = creation.input.definition.reference.object
        let start = try store.readTaskDefinitionContent(.name(creation.input.definition.title))
        let rule = try store.readRecurringTask(.definition(object))
        XCTAssertThrowsError(try store.readTarget(.definition(object))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition)
        }
        let heading = try ContentBlock(id: .fresh(), content: .heading(level: 2, text: "Shared checklist"))
        let request = definitionEdit(start, title: "Renamed", priority: .important, edits: [.insert(heading, before: nil)])
        let receipt = try committed(store.commitTaskDefinition(request))
        XCTAssertEqual(try counts(store), [1, 0, 2, 2])
        XCTAssertEqual(try store.readRecurringTask(.definition(object)), rule)
        XCTAssertEqual(receipt.output.document.blocks.last, heading)
        XCTAssertEqual(receipt.output.definition.priority, .important)
        XCTAssertEqual(try store.resolveTaskDefinition(request.reference), .alreadyCommitted(receipt))
        try assertWrongDefinitionReplay(request, in: store)
        let undone = try applyDefinitionHistory(.undo, in: store)
        XCTAssertEqual(undone.document.blocks, start.document.blocks)
        XCTAssertEqual(undone.definition.title, start.definition.title)
        XCTAssertEqual(undone.definition.priority, start.definition.priority)
        let redone = try applyDefinitionHistory(.redo, in: store)
        XCTAssertEqual(redone.document.blocks, receipt.output.document.blocks)
        XCTAssertEqual(try counts(store), [1, 0, 4, 4])
        XCTAssertEqual(try store.readRecurringTask(.definition(object)), rule)

        let query = try range(2, 6)
        let slots = try store.listTaskPlans(in: query, limit: 10)
        let chosen = try target(XCTUnwrap(slots.items.first))
        let completed = try committed(store.commit(finish(chosen))).output
        _ = try committed(store.commitTaskDefinition(definitionEdit(redone, title: "Still shared")))
        XCTAssertEqual(try XCTUnwrap(store.readTask(chosen.reference)).occurrence, completed.occurrence)
        XCTAssertThrowsError(try store.readTarget(.name("Still shared"))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition)
        }
        _ = try applyDefinitionHistory(.undo, in: store)
        _ = try applyHistory(historyCommand(.undo, at: time("2026-03-20T08:00:00Z"), in: store), in: store)
        XCTAssertEqual(try store.readTask(chosen.reference)?.occurrence.state, .pending)
        XCTAssertEqual(try store.readRecurringTask(.definition(object)), rule)
        let second = try target(XCTUnwrap(slots.items.dropFirst().first))
        _ = try committed(store.commit(finish(second)))
        XCTAssertEqual(try counts(store)[1], 2)
        XCTAssertThrowsError(try store.readTarget(.definition(object))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition)
        }
        let beforePause = try store.readTaskDefinitionContent(.definition(object))
        _ = try committed(store.changeRecurringTask(change(rule, day: 6, edit: .pause)))
        XCTAssertEqual(try store.readTaskDefinitionContent(.definition(object)), beforePause)
    }

    func testDefinitionReferencePagingSkipsNeitherZeroExecutionNorSameNameDefinitions() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let left = try creation(), right = try creation()
        _ = try committed(store.createRecurringTask(left))
        _ = try committed(store.createRecurringTask(right))
        let first = try store.listTaskDefinitions(limit: 1, after: nil)
        let second = try store.listTaskDefinitions(limit: 1, after: XCTUnwrap(first.next))
        XCTAssertEqual(Set((first.items + second.items).map(\.content)), Set([left.input.document.version, right.input.document.version]))
        XCTAssertNil(second.next)
        XCTAssertThrowsError(try store.readTaskDefinitionContent(.name(left.input.definition.title))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName)
        }
        XCTAssertEqual(try counts(store), [2, 0, 2, 2])
    }

    func testRemovingRuleEvidenceDoesNotTurnTheDefinitionIntoAnOldTask() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let request = try creation()
        _ = try committed(store.createRecurringTask(request))
        try fixture.sql("""
            DELETE FROM task_recurrence_applications;
            DELETE FROM task_recurrence_rules;
            DELETE FROM business_effects;
            UPDATE store_scope SET business_head = 0;
            DELETE FROM requests;
            """)
        XCTAssertThrowsError(try store.readTarget(.name(request.input.definition.title))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testReadOnlyDerivationAndTwoConnectionsCompleteOneStableOccurrence() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let request = try creation()
        let creationReceipt = try committed(first.createRecurringTask(request))
        XCTAssertEqual(creationReceipt.output, request.input)
        let window = try range(2, 6)
        let before = try counts(first)
        XCTAssertEqual(before, [1, 0, 1, 1])
        let left = try first.listTaskPlans(in: window, limit: 50)
        let right = try second.listTaskPlans(in: window, limit: 50)
        XCTAssertEqual(left.items, right.items)
        XCTAssertEqual(left.items.count, 3)
        XCTAssertEqual(try counts(first), before)
        let selected = try target(left.items[1]), competing = try target(right.items[1])
        XCTAssertEqual(selected, competing)
        XCTAssertEqual(selected.basis, .absent)
        let completion = try finish(selected), winner = try committed(first.commit(completion))
        XCTAssertEqual(winner.output.occurrence.reference, selected.reference)
        XCTAssertEqual(winner.output.occurrence.facts.count, 1)
        XCTAssertEqual(winner.output.occurrence.state, .completed)
        XCTAssertEqual(try second.commit(finish(competing)), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try second.commit(completion), .alreadyCommitted(winner))
        XCTAssertEqual(try counts(first), [1, 1, 2, 2])
        XCTAssertThrowsError(try first.readTarget(.name(request.input.definition.title)))
        XCTAssertTrue(try first.listTasks(limit: 50, after: nil).items.isEmpty)
        try first.close()
        try second.close()

        let reopened = try fixture.open(); defer { try? reopened.close() }
        let restored = try reopened.listTaskPlans(in: window, limit: 50)
        XCTAssertEqual(Set(restored.items.map(\.reference)), Set(left.items.map(\.reference)))
        XCTAssertEqual(restored.items.filter {
            if case .recorded(let row) = $0 { return row.occurrence.state == .completed }
            return false
        }.count, 1)
        XCTAssertEqual(try reopened.resolveRecurringTaskCreation(request.reference), .alreadyCommitted(creationReceipt))
        XCTAssertEqual(try reopened.resolve(completion.reference), .alreadyCommitted(winner))
    }

    func testActualPlanOverlapIncludesEarlierIntervalsAndMovedExecutionOnce() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let request = try creation(timing: .allDay(dayCount: 2))
        _ = try committed(store.createRecurringTask(request))
        let firstDate = try range(2, 2)
        let selected = try target(XCTUnwrap(store.listTaskPlans(in: firstDate, limit: 10).items.first))
        let overlap = try range(3, 3)
        let derivedOnSecondDay = try target(XCTUnwrap(store.listTaskPlans(in: overlap, limit: 10).items.first))
        XCTAssertEqual(derivedOnSecondDay, selected)
        let completed = try committed(store.commit(finish(selected))).output
        let before = try store.listTaskPlans(in: overlap, limit: 10)
        XCTAssertEqual(before.items.map(\.reference), [selected.reference])
        let zone = try PlanningTimeZone("UTC")
        let period = try PlannedInterval(start: time("2026-03-12T09:00:00Z"), endExclusive: time("2026-03-12T11:00:00Z"), timeZone: zone)
        let edit = TaskAggregateTimingEdit(reference: selected.reference, patch: .init(plan: .set(period)),
            context: .init(expectedRevision: completed.occurrence.revision, newRevision: .fresh()))
        let move = LocalTaskRequest(reference: ref(), mutation: .timing(edit))
        _ = try committed(store.commit(move))
        XCTAssertTrue(try store.listTaskPlans(in: overlap, limit: 20).items.isEmpty)
        let destination = try store.listTaskPlans(in: range(12, 12), limit: 20)
        XCTAssertEqual(destination.items.filter { $0.reference == selected.reference }.count, 1)
        XCTAssertEqual(destination.items.filter { $0.reference == selected.reference }.first?.plan, .interval(period))
    }

    func testAnInvalidAdjustedIntervalCanCompleteAndAnExplicitClearChangesThePlan() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let interval = try CalendarRecurrenceTiming.interval(start: .init(hour: 2, minute: 10),
            end: .init(hour: 2, minute: 40), endDayOffset: 0)
        let request = try creation(pattern: .daily, timing: interval, zone: "America/New_York", start: 8)
        _ = try committed(store.createRecurringTask(request))
        let query = try range(8, 8)
        let page = try store.listTaskPlans(in: query, limit: 20)
        XCTAssertTrue(page.items.isEmpty)
        let selected = try target(XCTUnwrap(page.unresolved.first))
        guard case .unresolved(let problem) = selected.slot.plan else { return XCTFail("Expected an unresolved interval") }
        XCTAssertEqual(problem.problem, .invalidAdjustedInterval)
        XCTAssertEqual(problem.timeZone.identifier, "America/New_York")
        let done = try committed(store.commit(finish(selected))).output
        XCTAssertEqual(done.occurrence.timing.plan, selected.slot.plan)
        XCTAssertEqual(done.occurrence.state, .completed)
        let withDeadline = try appendTiming(.init(deadline: .set(.instant(time("2026-03-08T21:00:00Z")))), after: done, to: store)
        XCTAssertEqual(withDeadline.occurrence.timing.plan, selected.slot.plan)
        let cleared = try appendTiming(.init(plan: .clear), after: withDeadline, to: store)
        XCTAssertEqual(cleared.occurrence.timing.plan, .unscheduled)
        XCTAssertTrue(try store.listTaskPlans(in: query, limit: 20).unresolved.isEmpty)
    }

    func testFirstDerivedCompletionCanBeUndoneAndRedoneWithoutReplacingTheOccurrence() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let timing = try CalendarRecurrenceTiming.interval(start: .init(hour: 2, minute: 10),
            end: .init(hour: 2, minute: 40), endDayOffset: 0)
        _ = try committed(store.createRecurringTask(creation(pattern: .daily, timing: timing, zone: "America/New_York", start: 8)))
        let query = try range(8, 8)
        let selection = try target(XCTUnwrap(store.listTaskPlans(in: query, limit: 20).unresolved.first))
        let request = try finish(selection)
        let original = try committed(store.commit(request))
        let completed = original.output
        let undo = try historyCommand(.undo, at: time("2026-03-09T08:00:00Z"), in: store)
        let undone = try applyHistory(undo, in: store)
        XCTAssertEqual(undone.occurrence.state, .pending)
        XCTAssertNil(undone.occurrence.effectiveState.completion)
        XCTAssertEqual(try store.listTaskPlans(in: query, limit: 20).unresolved, [.recorded(undone)])
        let redo = try historyCommand(.redo, at: time("2026-03-10T08:00:00Z"), in: store)
        let redone = try applyHistory(redo, in: store)
        XCTAssertEqual(redone.occurrence.effectiveState, completed.occurrence.effectiveState)
        XCTAssertEqual(try store.listTaskPlans(in: query, limit: 20).unresolved, [.recorded(redone)])
        for result in [completed, undone, redone] {
            XCTAssertEqual(result.occurrence.reference, selection.reference)
            XCTAssertEqual(result.occurrence.recurrence, completed.occurrence.recurrence)
            XCTAssertEqual(result.occurrence.timing.plan, selection.slot.plan)
        }
        XCTAssertEqual(Array(redone.occurrence.facts.dropLast(2)), completed.occurrence.facts)
        XCTAssertEqual(redone.occurrence.facts.suffix(2).compactMap { $0.restoration?.original }, [request.reference, request.reference])
        XCTAssertEqual(redone.occurrence.facts.suffix(2).map(\.time.recordedAt), [undo.time, redo.time])
        XCTAssertEqual(undone.occurrence.revision, undo.newRevision)
        XCTAssertEqual(redone.occurrence.revision, redo.newRevision)
        XCTAssertEqual(Set([completed, undone, redone].map(\.occurrence.revision)).count, 3)
        XCTAssertEqual(try store.resolve(request.reference), .alreadyCommitted(original))
        XCTAssertEqual(try store.commit(request), .alreadyCommitted(original))
        XCTAssertEqual(try counts(store), [1, 1, 4, 4])
    }

    func testSameTrackRuleChangesAndPauseKeepFactsAndExplicitlyFixedPlans() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let request = try creation()
        _ = try committed(store.createRecurringTask(request))
        let task = request.input.definition.reference.object
        let original = try store.readRecurringTask(.definition(task))
        let fixed = try target(XCTUnwrap(store.listTaskPlans(in: range(6, 6), limit: 20).items.first))
        let oldFuture = try target(XCTUnwrap(store.listTaskPlans(in: range(9, 9), limit: 20).items.first))
        let completedFuture = try target(XCTUnwrap(store.listTaskPlans(in: range(11, 11), limit: 20).items.first))
        let completed = try committed(store.commit(finish(completedFuture))).output
        let physical = ObjectRevision.fresh()
        _ = try store.queue.write { db in try store.materializeRecurrence(oldFuture, revision: physical, in: db) }
        let fix = TaskAggregateTimingEdit(reference: fixed.reference, patch: .init(),
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), recurrenceTarget: fixed, fixesRecurrence: true)
        let pinned = try committed(store.commit(.init(reference: ref(), mutation: .timing(fix)))).output
        XCTAssertTrue(pinned.occurrence.recurrence?.explicitlyFixed == true)
        XCTAssertTrue(pinned.occurrence.facts.isEmpty)
        let replacement = try TaskRecurrenceRule(revision: .fresh(), track: original.rule.track, timeZone: .init("UTC"),
            schedule: .calendar(anchor: day(2), pattern: .weekly([.monday, .friday]), timing: .point(.init(hour: 11, minute: 0))))
        let replacementRequest = try change(original, day: 6, edit: .replace(replacement))
        let updated = try committed(store.changeRecurringTask(replacementRequest))
        XCTAssertEqual(try store.changeRecurringTask(replacementRequest), .alreadyCommitted(updated))
        XCTAssertEqual(try store.commit(finish(oldFuture)), .rejected(.expectedStateMismatch))
        let newFuture = try target(XCTUnwrap(store.listTaskPlans(in: range(9, 9), limit: 20).items.first))
        XCTAssertEqual(newFuture.reference, oldFuture.reference)
        XCTAssertNotEqual(newFuture.slot.plan, oldFuture.slot.plan)
        XCTAssertEqual(newFuture.basis, .unprotected(physical))
        XCTAssertThrowsError(try store.readTaskDefinitionContent(.occurrence(oldFuture.reference))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .missingTarget)
        }
        let forgedAbsence = TaskRecurrenceSelection(reference: newFuture.reference, slot: newFuture.slot,
            basis: .absent, application: newFuture.application)
        XCTAssertEqual(try store.commit(finish(forgedAbsence)), .rejected(.expectedStateMismatch))
        let paused = try committed(store.changeRecurringTask(change(updated.output, day: 9, edit: .pause))).output
        let resumed = try committed(store.changeRecurringTask(change(paused, day: 13, edit: .resume))).output
        XCTAssertEqual(resumed.availability, .active)
        XCTAssertEqual(try store.listTaskPlans(in: range(9, 12), limit: 20).items, [.recorded(completed)])
        XCTAssertEqual(try store.readTask(fixed.reference), pinned)
        let beforeClose = try counts(store)
        XCTAssertEqual(Array(beforeClose.prefix(2)), [1, 3])
        XCTAssertTrue(try XCTUnwrap(store.readTask(oldFuture.reference)).occurrence.facts.isEmpty)
        XCTAssertEqual(try store.commit(finish(newFuture)), .rejected(.expectedStateMismatch))
    }

    func testNewTrackUsesExplicitLowerBoundAndDoesNotBackfillEarlierAnchor() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let request = try creation()
        _ = try committed(store.createRecurringTask(request))
        let initial = try store.readRecurringTask(.definition(request.input.definition.reference.object))
        let replacement = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .elapsed(anchor: time("2026-03-01T08:00:00Z"), everySeconds: 86_400, timing: .point))
        let omitted = try change(initial, day: 6, edit: .replace(replacement))
        XCTAssertEqual(try store.changeRecurringTask(omitted), .rejected(.invalidInput))
        let beforeCut = try change(initial, day: 6, edit: .replace(replacement), first: .instant(time("2026-03-05T23:59:00Z")))
        XCTAssertEqual(try store.changeRecurringTask(beforeCut), .rejected(.invalidInput))
        let explicit = try change(initial, day: 6, edit: .replace(replacement), first: .instant(time("2026-03-06T09:00:00Z")))
        let inserted = try committed(store.changeRecurringTask(explicit))
        XCTAssertEqual(try store.changeRecurringTask(explicit), .alreadyCommitted(inserted))
        XCTAssertTrue(try store.listTaskPlans(in: range(6, 6), limit: 10).items.isEmpty)
        let first = try target(XCTUnwrap(store.listTaskPlans(in: range(7, 7), limit: 10).items.first))
        XCTAssertEqual(first.slot.key, .init(track: replacement.track, coordinate: .elapsed(6)))
        XCTAssertEqual(try store.resolveRecurringTaskChange(explicit.reference), .alreadyCommitted(inserted))
    }

    func testOCRCannotBindDerivedCompletionOrGiveItsReservedIdentityToARuleChange() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let recurring = try creation()
        _ = try committed(store.createRecurringTask(recurring))
        let initial = try store.readRecurringTask(.definition(recurring.input.definition.reference.object))
        let selected = try target(XCTUnwrap(store.listTaskPlans(in: range(2, 2), limit: 10).items.first))
        let task = try TaskAggregateExamples.snapshot(900)
        _ = try committed(store.commit(TaskAggregateExamples.request(.create(task))))
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let ready = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        let derived = try finish(selected)
        let deniedBinding = OCRStoreExamples.change(ready, edit: .bindTarget(.task(derived)))
        let before = try counts(store)
        XCTAssertEqual(try store.commitOCR(deniedBinding), .rejected(.invalidInput))
        let scheduled = reminders([try time("2026-03-02T09:00:00Z")], for: selected)
        let reminderBinding = OCRStoreExamples.change(ready, edit: .bindTarget(.task(scheduled)))
        XCTAssertEqual(try store.commitOCR(reminderBinding), .rejected(.invalidInput))
        XCTAssertEqual(try counts(store), before)
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), ready)
        XCTAssertNil(try store.resolve(derived.reference))
        let ordinaryState = try TaskAggregateExamples.state(task, command: .complete)
        let ordinaryTarget = TaskAggregateExamples.request(ordinaryState)
        let bound = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(ready, edit: .bindTarget(.task(ordinaryTarget)))))
        let intent = try TaskRecurrenceChange(reference: ordinaryTarget.reference, task: initial.task, expected: initial.commit,
            boundary: .init(track: initial.rule.track, coordinate: .civil(day(4))), edit: .pause)
        let beforeChange = try counts(store)
        XCTAssertEqual(try store.changeRecurringTask(intent), .rejected(.requestIdentityMismatch))
        let shared = try store.readTaskDefinitionContent(.definition(initial.task))
        let edit = definitionEdit(shared, title: "Cannot take an existing request").edit
        XCTAssertEqual(try store.commitTaskDefinition(.init(reference: ordinaryTarget.reference, edit: edit)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try counts(store), beforeChange)
        XCTAssertEqual(try store.readRecurringTask(.definition(initial.task)), initial)
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), bound)
    }

    private func appendTiming(_ patch: OccurrenceTimingPatch, after item: TaskAggregateSnapshot, to store: TemporaryTaskStore) throws
        -> TaskAggregateSnapshot {
        let edit = TaskAggregateTimingEdit(reference: item.occurrence.reference, patch: patch,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()))
        return try committed(store.commit(LocalTaskRequest(reference: ref(), mutation: .timing(edit)))).output
    }

    private func creation(pattern: CalendarRecurrencePattern = .weekly([.monday, .wednesday, .friday]),
                          timing: CalendarRecurrenceTiming = .allDay(dayCount: 1), zone: String = "UTC", start: Int = 2) throws
        -> TaskRecurrenceCreation {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Calendar task", kind: .repeating)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [try .init(id: .fresh(), content: .paragraph("Notes"))])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init(zone),
            schedule: .calendar(anchor: day(start), pattern: pattern, timing: timing))
        return try .init(reference: ref(), input: .init(definition: definition, document: document, rule: rule))
    }

    private func finish(_ selection: TaskRecurrenceSelection) throws -> LocalTaskRequest {
        let event = try time("2026-03-04T08:12:30Z")
        return .init(reference: ref(), mutation: .state(.init(reference: selection.reference, command: .complete,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()),
            fact: .init(occurredAt: .known(event), recordedAt: event, source: .user), recurrenceTarget: selection)))
    }

    private func reminders(_ values: [Instant], for selection: TaskRecurrenceSelection) -> LocalTaskRequest {
        .init(reference: ref(), mutation: .reminders(.init(reference: selection.reference,
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), reminders: values, recurrenceTarget: selection)))
    }

    private func change(_ head: TaskRecurrenceHead, day cutoff: Int, edit: TaskRecurrenceChange.Edit,
                        first: TaskRecurrenceChange.NewTrackStart? = nil) throws -> TaskRecurrenceChange {
        try .init(reference: ref(), task: head.task, expected: head.commit,
            boundary: .init(track: head.rule.track, coordinate: .civil(day(cutoff))), edit: edit, newTrackStart: first)
    }

    private func target(_ row: TaskRecurrencePlanItem) throws -> TaskRecurrenceSelection {
        guard case .derived(_, let selection) = row else { throw TaskRecurrenceValidation.invalidSlot }
        return selection
    }

    private func definitionEdit(_ value: TaskDefinitionContent, title: String, priority: TaskPriority? = nil,
                                edits: [DocumentEdit] = []) -> TaskDefinitionRequest {
        .init(reference: ref(), edit: .init(expected: value.definition.reference, newRevision: .fresh(), title: title, priority: priority,
            documentContext: .init(owner: value.document.owner, expectedRevision: value.document.revision, newRevision: .fresh()),
            documentEdits: edits))
    }

    private func assertWrongDefinitionReplay(_ request: TaskDefinitionRequest, in store: TemporaryTaskStore) throws {
        let edit = request.edit, context = edit.documentContext
        let wrongOwner = DocumentEditContext(owner: .init(object: context.owner.object, kind: .record),
            expectedRevision: context.expectedRevision, newRevision: context.newRevision)
        let repeated = TaskDefinitionRequest(reference: request.reference, edit: .init(expected: edit.expected, newRevision: edit.newRevision,
            title: edit.title, priority: edit.priority, documentContext: wrongOwner, documentEdits: edit.documentEdits))
        XCTAssertEqual(try store.commitTaskDefinition(repeated), .rejected(.invalidInput))
        let foreign = ObjectRef(library: .fresh(), object: edit.expected.object.object)
        let wrongScope = TaskDefinitionRequest(reference: request.reference, edit: .init(
            expected: .init(object: foreign, revision: edit.expected.revision), newRevision: edit.newRevision, title: edit.title,
            priority: edit.priority, documentContext: edit.documentContext, documentEdits: edit.documentEdits))
        XCTAssertEqual(try store.commitTaskDefinition(wrongScope), .rejected(.scopeMismatch))
    }

    private func applyDefinitionHistory(_ direction: BusinessHistoryDirection, in store: TemporaryTaskStore) throws -> TaskDefinitionContent {
        let state = try store.readBusinessHistory()
        guard case .ready(let candidate) = state.availability(direction) else { throw TaskPersistenceError.corruptRecord }
        let command = try BusinessHistoryCommand(reference: ref(), direction: direction, candidate: candidate,
            newRevision: .fresh(), newContentRevision: .fresh(), time: time("2026-03-20T08:00:00Z"))
        let receipt = try committed(store.commitBusinessHistory(command))
        guard case .taskDefinition(let output) = receipt.output.output else { throw TaskPersistenceError.corruptRecord }
        return output
    }

    private func historyCommand(_ direction: BusinessHistoryDirection, at time: Instant, in store: TemporaryTaskStore) throws
        -> BusinessHistoryCommand {
        guard case .ready(let candidate) = try store.readBusinessHistory().availability(direction) else {
            throw TaskPersistenceError.corruptRecord
        }
        return try .init(reference: ref(), direction: direction, candidate: candidate, newRevision: .fresh(), time: time)
    }

    private func applyHistory(_ command: BusinessHistoryCommand, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let receipt = try committed(store.commitBusinessHistory(command))
        XCTAssertEqual(receipt.request, command.reference)
        XCTAssertEqual(try store.resolveBusinessHistory(command.reference), .alreadyCommitted(receipt))
        guard case .occurrence(let task) = receipt.output.output else { throw TaskPersistenceError.corruptRecord }
        return task
    }

    private func committed<Value>(_ outcome: CommitOutcome<Value>) throws -> CommitReceipt<Value> {
        guard case .committed(let receipt) = outcome else { throw TaskAggregateError.invalidAggregate }
        return receipt
    }

    private func counts(_ store: TemporaryTaskStore) throws -> [Int] {
        try store.queue.read { db in
            try ["tasks", "occurrences", "requests", "business_effects"].map {
                try XCTUnwrap(Int.fetchOne(db, sql: "SELECT count(*) FROM " + $0))
            }
        }
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func day(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 3, day: day) }
    private func range(_ first: Int, _ last: Int) throws -> OccurrencePlanRange {
        try .init(dates: .init(start: day(first), inclusiveEnd: day(last)), zone: .init("UTC"))
    }
    private func time(_ iso: String) throws -> Instant { try .init(XCTUnwrap(ISO8601DateFormatter().date(from: iso))) }
}

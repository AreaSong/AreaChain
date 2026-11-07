import CoreContracts
import Domain
import XCTest

final class DomainTaskOccurrenceTests: XCTestCase {
    func testDefinitionRejectsBlankTitleAndPreservesLiteralText() throws {
        let reference = ObjectRevisionRef(object: ContractExamples.task, revision: DomainExamples.taskRevision)
        for title in ["", " \t\n"] {
            XCTAssertThrowsError(try TaskDefinition(reference: reference, title: title, kind: .oneTime)) { error in
                XCTAssertEqual(error as? DomainValidation, .blankTitle)
            }
        }
        let literal = "  第一行\n第二行  "
        let definition = try TaskDefinition(reference: reference, title: literal, kind: .oneTime)
        XCTAssertEqual(definition.title, literal)
        XCTAssertEqual(definition.reference, reference)
    }

    func testInactiveDefinitionsDoNotCreateNewOccurrences() throws {
        for availability in [TaskDefinition.Availability.paused, .ended] {
            let definition = try TaskDefinition(reference: .init(object: ContractExamples.task,
                revision: DomainExamples.taskRevision), title: "已停止的定义", kind: .repeating, availability: availability)
            XCTAssertThrowsError(try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID,
                revision: DomainExamples.initialRevision)) { error in
                XCTAssertEqual(error as? DomainValidation, .inactiveDefinition)
            }
        }
    }

    func testCompleteChangesOnlySelectedOccurrenceAndDoesNotCascade() throws {
        let parent = try DomainExamples.occurrence()
        let child = try DomainExamples.occurrence(object: DomainExamples.childTask)
        let before = [parent, child]
        let result = try parent.applying(.complete, context: DomainExamples.edit(), fact: DomainExamples.fact(2_000))
        guard case .changed(let completed) = result else { return XCTFail("首次完成应产生领域变化") }
        let after = [completed, child]
        XCTAssertEqual(after[0].state, .completed)
        XCTAssertEqual(after[0].revision, DomainExamples.changedRevision)
        XCTAssertEqual(after[0].facts.map(\.command), [.complete])
        XCTAssertEqual(after[1], before[1])
        XCTAssertEqual(after[1].state, .pending)
        XCTAssertEqual(before[0].state, .pending)
    }

    func testReopenRetainsCompletionFactAndRecordsSeparateReopenTime() throws {
        let original = try DomainExamples.occurrence()
        let completed = try original.applying(.complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(2_000)).occurrence
        let reopened = try completed.applying(.reopen,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
            fact: DomainExamples.fact(3_000)).occurrence
        XCTAssertEqual(reopened.reference, original.reference)
        XCTAssertEqual(reopened.state, .pending)
        XCTAssertEqual(reopened.facts.map(\.command), [.complete, .reopen])
        XCTAssertEqual(reopened.facts[0].time.occurredAt, .known(try DomainExamples.instant(2_000)))
        XCTAssertEqual(reopened.facts[1].time.occurredAt, .known(try DomainExamples.instant(3_000)))
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.facts.count, 1)
    }

    func testReopeningParentDoesNotReopenCompletedChild() throws {
        let completedParent = try DomainExamples.occurrence().applying(.complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(100)).occurrence
        let completedChild = try DomainExamples.occurrence(object: DomainExamples.childTask).applying(.complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(200)).occurrence
        let reopenedParent = try completedParent.applying(.reopen,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
            fact: DomainExamples.fact(300)).occurrence
        let after = [reopenedParent, completedChild]
        XCTAssertEqual(after[0].state, .pending)
        XCTAssertEqual(after[1].state, .completed)
        XCTAssertEqual(after[1].facts.map(\.command), [.complete])
        XCTAssertEqual(after[1].facts[0].time.occurredAt, .known(try DomainExamples.instant(200)))
    }

    func testRepeatedCompleteIsNoChangeAndCannotRewriteFactTimeOrRevision() throws {
        let completed = try DomainExamples.occurrence().applying(.complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(2_000)).occurrence
        let repeated = try completed.applying(.complete,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
            fact: DomainExamples.fact(9_000))
        XCTAssertEqual(repeated, .noChange(completed))
        XCTAssertEqual(repeated.occurrence.facts.count, 1)
        XCTAssertEqual(repeated.occurrence.facts[0].time.recordedAt, try DomainExamples.instant(2_000))
    }

    func testRepeatedStartCancelSkipAndPendingReopenAreNoChange() throws {
        let pending = try DomainExamples.occurrence(allowsSkipping: true)
        XCTAssertEqual(try pending.applying(.reopen, context: DomainExamples.edit(), fact: DomainExamples.fact(1)),
                       .noChange(pending))
        for command in [OccurrenceCommand.start, .cancel, .skip] {
            let changed = try pending.applying(command, context: DomainExamples.edit(), fact: DomainExamples.fact(2)).occurrence
            let repeated = try changed.applying(command,
                context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
                fact: DomainExamples.fact(3))
            XCTAssertEqual(repeated, .noChange(changed))
        }
    }

    func testSkipRequiresExplicitEligibilityAndTerminalStateRequiresReopen() throws {
        let pending = try DomainExamples.occurrence()
        XCTAssertThrowsError(try pending.applying(.skip, context: DomainExamples.edit(), fact: DomainExamples.fact(1))) { error in
            XCTAssertEqual(error as? DomainValidation, .skippingNotAllowed)
        }
        let cancelled = try pending.applying(.cancel, context: DomainExamples.edit(), fact: DomainExamples.fact(2)).occurrence
        XCTAssertThrowsError(try cancelled.applying(.complete,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
            fact: DomainExamples.fact(3))) { error in
            XCTAssertEqual(error as? DomainValidation, .invalidTransition(from: .cancelled, command: .complete))
        }
        XCTAssertEqual(pending.state, .pending)
        XCTAssertEqual(pending.facts, [])
        XCTAssertEqual(cancelled.state, .cancelled)
    }

    func testSkippedAndCancelledAreDistinctAndBothCanReopen() throws {
        let pending = try DomainExamples.occurrence(allowsSkipping: true)
        let skipped = try pending.applying(.skip, context: DomainExamples.edit(), fact: DomainExamples.fact(2)).occurrence
        let cancelled = try pending.applying(.cancel, context: DomainExamples.edit(), fact: DomainExamples.fact(2)).occurrence
        XCTAssertNotEqual(skipped.state, cancelled.state)
        for closed in [skipped, cancelled] {
            let reopened = try closed.applying(.reopen,
                context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
                fact: DomainExamples.fact(3)).occurrence
            XCTAssertEqual(reopened.state, .pending)
            XCTAssertEqual(reopened.facts.first, closed.facts.first)
            XCTAssertEqual(reopened.facts.last?.command, .reopen)
        }
    }

    func testStartAndCompletePreserveActualStartAsSeparateFact() throws {
        let started = try DomainExamples.occurrence().applying(.start, context: DomainExamples.edit(),
            fact: DomainExamples.fact(100)).occurrence
        let completed = try started.applying(.complete,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
            fact: DomainExamples.fact(200)).occurrence
        XCTAssertEqual(completed.facts.map(\.command), [.start, .complete])
        XCTAssertEqual(completed.facts.map(\.time.occurredAt),
                       [.known(try DomainExamples.instant(100)), .known(try DomainExamples.instant(200))])
    }

    func testUnknownFactTimeStaysUnknownRatherThanBecomingPlanOrRecordingTime() throws {
        let original = try DomainExamples.occurrence()
        let completed = try original.applying(.complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(2_000, unknown: true)).occurrence
        XCTAssertEqual(completed.facts[0].time.occurredAt, .unknown)
        XCTAssertEqual(completed.facts[0].time.recordedAt, try DomainExamples.instant(2_000))
        XCTAssertEqual(completed.facts[0].time.source, .imported)
    }

    func testStaleOrUnchangedRevisionRejectsWithoutModifyingOriginal() throws {
        let original = try DomainExamples.occurrence()
        let attempts: [(OccurrenceEditContext, DomainValidation)] = [
            (DomainExamples.edit(from: DomainExamples.taskRevision), .staleRevision),
            (DomainExamples.edit(to: DomainExamples.initialRevision), .unchangedRevision)
        ]
        for (context, expected) in attempts {
            XCTAssertThrowsError(try original.applying(.complete, context: context, fact: DomainExamples.fact(2))) { error in
                XCTAssertEqual(error as? DomainValidation, expected)
            }
        }
        XCTAssertEqual(original.state, .pending)
        XCTAssertEqual(original.revision, DomainExamples.initialRevision)
        XCTAssertEqual(original.facts, [])
    }

    func testReschedulingKeepsOccurrenceIdentityFactsDeadlineAndReminders() throws {
        let definition = try DomainExamples.definition()
        let timing = OccurrenceTiming(deadline: .instant(try DomainExamples.instant(3_000)),
                                      reminders: [try DomainExamples.instant(500)])
        let pending = try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID,
            revision: DomainExamples.initialRevision, timing: timing)
        let completed = try pending.applying(.complete, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let plan = OccurrencePlan.allDay(try .singleDay(CivilDate(year: 2026, month: 11, day: 9)))
        let changed = try completed.rescheduling(to: plan,
            context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision)).occurrence
        XCTAssertEqual(changed.reference, completed.reference)
        XCTAssertEqual(changed.definitionRevision, definition.reference)
        XCTAssertEqual(changed.state, .completed)
        XCTAssertEqual(changed.facts, completed.facts)
        XCTAssertEqual(changed.timing.deadline, timing.deadline)
        XCTAssertEqual(changed.timing.reminders, timing.reminders)
        XCTAssertEqual(changed.timing.plan, plan)
        XCTAssertEqual(completed.timing.plan, .unscheduled)
    }

    func testRepeatedPlanIsNoChangeAndStalePlanEditFails() throws {
        let original = try DomainExamples.occurrence()
        XCTAssertEqual(try original.rescheduling(to: .unscheduled, context: DomainExamples.edit()), .noChange(original))
        XCTAssertThrowsError(try original.rescheduling(to: .unscheduled,
            context: DomainExamples.edit(from: DomainExamples.changedRevision))) { error in
            XCTAssertEqual(error as? DomainValidation, .staleRevision)
        }
    }
}

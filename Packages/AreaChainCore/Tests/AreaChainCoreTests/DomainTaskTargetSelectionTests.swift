import CoreContracts
import Domain
import XCTest

final class DomainTaskTargetSelectionTests: XCTestCase {
    private let scope = LibraryScope(library: ContractExamples.library)

    func testOneTimeDefinitionResolvesOnlyItsUniqueOccurrence() throws {
        let definition = try DomainExamples.definition()
        let occurrence = try DomainExamples.occurrence()
        let selection = try FrozenOccurrenceSelection.freeze([.definition(definition, occurrences: [occurrence])], in: scope)
        XCTAssertEqual(selection.targets.map(\.reference),
                       [OccurrenceRef(task: ContractExamples.task, occurrence: DomainExamples.occurrenceID)])
        XCTAssertEqual(selection.targets[0].definitionRevision, definition.reference)
    }

    func testRepeatingDefinitionDoesNotDefaultToItsOnlyKnownOccurrence() throws {
        let definition = try DomainExamples.definition(kind: .repeating)
        let occurrence = try DomainExamples.occurrence(kind: .repeating)
        XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze(
            [.definition(definition, occurrences: [occurrence])], in: scope)) { error in
            XCTAssertEqual(error as? TaskTargetSelectionError, .ambiguousDefinition(ContractExamples.task))
        }
        XCTAssertEqual(try FrozenOccurrenceSelection.freeze([.occurrence(occurrence)], in: scope).targets, [occurrence])
    }

    func testMissingOrAmbiguousOneTimeOccurrenceIsExplicitlyRejected() throws {
        let definition = try DomainExamples.definition()
        let first = try DomainExamples.occurrence()
        let second = try TaskOccurrence(definition: definition, id: .fresh(), revision: DomainExamples.initialRevision)
        for (occurrences, expected) in [
            ([TaskOccurrence](), TaskTargetSelectionError.missingOccurrence(ContractExamples.task)),
            ([first, second], .ambiguousDefinition(ContractExamples.task))
        ] {
            XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze(
                [.definition(definition, occurrences: occurrences)], in: scope)) { error in
                XCTAssertEqual(error as? TaskTargetSelectionError, expected)
            }
        }
    }

    func testMixedSelectionRejectsOtherKindsInsteadOfSilentlyCompletingTasks() throws {
        let task = try DomainExamples.occurrence()
        for kind in [ContentObjectKind.note, .resource, .bookmark, .tag, .collection, .workflow] {
            let other = ContentObjectSnapshot(reference: .init(object: ContractExamples.note,
                revision: DomainExamples.taskRevision), kind: kind)
            XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze([.occurrence(task), .other(other)], in: scope)) { error in
                XCTAssertEqual(error as? TaskTargetSelectionError, .inapplicableObject(ContractExamples.note, kind))
            }
            XCTAssertEqual(task.state, .pending)
            XCTAssertEqual(task.facts, [])
        }
    }

    func testIdenticalTargetsAreDeduplicatedAcrossDefinitionAndExplicitReferences() throws {
        let definition = try DomainExamples.definition()
        let occurrence = try DomainExamples.occurrence()
        let selection = try FrozenOccurrenceSelection.freeze([
            .definition(definition, occurrences: [occurrence, occurrence]), .occurrence(occurrence), .occurrence(occurrence)
        ], in: scope)
        XCTAssertEqual(selection.targets, [occurrence])
    }

    func testFrozenSelectionDoesNotFollowLaterInputChangesOrRescheduling() throws {
        let first = try DomainExamples.occurrence()
        var candidates = [TaskTargetCandidate.occurrence(first)]
        let frozen = try FrozenOccurrenceSelection.freeze(candidates, in: scope)
        let plan = OccurrencePlan.allDay(try .singleDay(CivilDate(year: 2026, month: 11, day: 10)))
        let changed = try first.rescheduling(to: plan, context: DomainExamples.edit()).occurrence
        candidates = [.occurrence(changed), .occurrence(try DomainExamples.occurrence(object: DomainExamples.childTask))]
        var copiedMembers = frozen.targets
        copiedMembers.removeAll()
        XCTAssertEqual(frozen.targets, [first])
        XCTAssertEqual(frozen.targets[0].timing.plan, .unscheduled)
        XCTAssertEqual(frozen.targets[0].revision, DomainExamples.initialRevision)
        XCTAssertEqual(candidates.count, 2)
    }

    func testSameIdentityWithConflictingSnapshotsIsRejected() throws {
        let first = try DomainExamples.occurrence()
        let completed = try first.applying(.complete, context: DomainExamples.edit(), fact: DomainExamples.fact(2)).occurrence
        XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze(
            [.occurrence(first), .occurrence(completed)], in: scope)) { error in
            XCTAssertEqual(error as? TaskTargetSelectionError, .conflictingOccurrence(first.reference))
        }
    }

    func testDefinitionCannotResolveAnotherTasksOccurrence() throws {
        let definition = try DomainExamples.definition()
        let unrelated = try DomainExamples.occurrence(object: DomainExamples.childTask)
        XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze(
            [.definition(definition, occurrences: [unrelated])], in: scope)) { error in
            XCTAssertEqual(error as? TaskTargetSelectionError, .wrongDefinition(unrelated.reference, expected: ContractExamples.task))
        }
    }

    func testPausedDefinitionDoesNotPreventHandlingItsExistingOccurrence() throws {
        let existing = try DomainExamples.occurrence()
        let paused = try TaskDefinition(reference: .init(object: ContractExamples.task, revision: DomainExamples.nextRevision),
            title: "已暂停", kind: .oneTime, availability: .paused)
        let selection = try FrozenOccurrenceSelection.freeze([.definition(paused, occurrences: [existing])], in: scope)
        let completed = try selection.targets[0].applying(.complete,
            context: DomainExamples.edit(), fact: DomainExamples.fact(2)).occurrence
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.definitionRevision.revision, DomainExamples.taskRevision)
        XCTAssertNotEqual(completed.definitionRevision.revision, paused.reference.revision)
    }

    func testCrossLibraryAndEmptySelectionsAreRejected() throws {
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.task.object)
        let occurrence = try DomainExamples.occurrence(object: foreign)
        XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze([.occurrence(occurrence)], in: scope)) { error in
            XCTAssertEqual(error as? ContractViolation,
                .libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary))
        }
        XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze([], in: scope)) { error in
            XCTAssertEqual(error as? TaskTargetSelectionError, .emptySelection)
        }
    }

    func testTwoOccurrencesOnSamePlanDateRemainTwoFrozenTargets() throws {
        let definition = try DomainExamples.definition(kind: .repeating)
        let plan = OccurrencePlan.allDay(try .singleDay(CivilDate(year: 2026, month: 11, day: 9)))
        let first = try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID,
            revision: DomainExamples.initialRevision, timing: .init(plan: plan))
        let second = try TaskOccurrence(definition: definition, id: .fresh(),
            revision: DomainExamples.initialRevision, timing: .init(plan: plan))
        let selection = try FrozenOccurrenceSelection.freeze([.occurrence(first), .occurrence(second)], in: scope)
        XCTAssertEqual(selection.targets.count, 2)
        XCTAssertNotEqual(selection.targets[0].reference, selection.targets[1].reference)
        XCTAssertEqual(selection.targets[0].timing.plan, selection.targets[1].timing.plan)
    }
}

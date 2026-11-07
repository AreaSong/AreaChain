import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class ApplicationPreparationFailureTests: XCTestCase {
    func testUnknownActionUnsupportedVersionAndInputActionMismatchReject() throws {
        let members = try DomainExamples.members(1)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        let input = try ApplicationExamples.input(members)
        let unknown = ActionContract(id: "unregistered", version: 1)
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input, contract: unknown)),
                       .notPrepared(.unknownAction("unregistered")))
        let unsupported = ActionContract(id: CompleteOccurrencesAction.definition.contract.id, version: 99)
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input, contract: unsupported)),
                       .notPrepared(.unsupportedVersion(unsupported, supported: 1)))
        let wrong = CompleteGroupAction.definition.contract
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input, contract: wrong)),
                       .notPrepared(.inputActionMismatch(expected: CompleteOccurrencesAction.definition.contract, actual: wrong)))
    }

    func testEmptyAndMixedInapplicableSelectionYieldNoPartialPlan() throws {
        let members = try DomainExamples.members(1)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input([]))),
                       .notPrepared(.selection(.emptySelection)))
        let note = ContentObjectSnapshot(reference: .init(object: ContractExamples.note,
            revision: DomainExamples.taskRevision), kind: .note)
        let input = try CompleteOccurrencesInput(candidates: [.occurrence(members[0]), .other(note)], extent: .explicitTargets,
            expectedMembershipRevision: DomainExamples.taskRevision, proposal: ApplicationExamples.proposal(members))
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input)),
                       .notPrepared(.selection(.inapplicableObject(ContractExamples.note, .note))))
        XCTAssertEqual(service.snapshot.members, members)
    }

    func testRepeatingDefinitionRemainsAmbiguousEvenWithOneKnownOccurrence() throws {
        let repeating = try DomainExamples.definition(kind: .repeating)
        let occurrence = try DomainExamples.occurrence(kind: .repeating)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy([occurrence]))
        let input = try CompleteOccurrencesInput(candidates: [.definition(repeating, occurrences: [occurrence])],
            extent: .explicitTargets, expectedMembershipRevision: DomainExamples.taskRevision,
            proposal: ApplicationExamples.proposal([occurrence]))
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input)),
                       .notPrepared(.selection(.ambiguousDefinition(ContractExamples.task))))
    }

    func testOneTimeDefinitionWithTwoExecutionsDoesNotPickFirst() throws {
        let definition = try DomainExamples.definition()
        let first = try DomainExamples.occurrence()
        let second = try TaskOccurrence(definition: definition,
            id: .init(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000009999")),
            revision: DomainExamples.initialRevision)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy([first, second]))
        let input = try CompleteGroupInput(root: .definition(definition, occurrences: [first, second]),
            expectedMembershipRevision: DomainExamples.taskRevision, proposal: ApplicationExamples.proposal([first, second]))
        XCTAssertEqual(service.prepare(IntentDraft<CompleteGroupAction>(input: input)),
                       .notPrepared(.selection(.ambiguousDefinition(ContractExamples.task))))
    }

    func testConflictingDuplicateSnapshotRejectsRatherThanPickingOne() throws {
        let original = try DomainExamples.occurrence()
        let changed = try original.applying(.start, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy([original]))
        let input = try ApplicationExamples.input([original, changed])
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input)),
                       .notPrepared(.selection(.conflictingOccurrence(original.reference))))
    }

    func testCrossLibraryTargetCannotUseLocalSnapshot() throws {
        let members = try DomainExamples.members(1)
        let foreign = try DomainExamples.occurrence(object: .init(library: ContractExamples.otherLibrary,
                                                                object: ContractExamples.task.object))
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input([foreign]))),
            .notPrepared(.scope(.libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary))))
    }

    func testAllMatchingAndGroupRejectInsufficientCoverage() throws {
        let members = try DomainExamples.members(1)
        for (coverage, groupIssue) in [(MembershipCoverage.unknown, GroupCompletionError.unknownCoverage),
                                       (.incomplete, .incompleteCoverage)] {
            let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members, coverage: coverage))
            XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(
                input: ApplicationExamples.input(members, extent: .allMatching))), .notPrepared(.insufficientCoverage(coverage)))
            XCTAssertEqual(try service.prepare(IntentDraft<CompleteGroupAction>(
                input: ApplicationExamples.group(members[0], targets: members))), .notPrepared(.hierarchy(groupIssue)))
        }
    }

    func testAllKnownAndAllMatchingCannotLabelSubsetAsEntireSnapshot() throws {
        let members = try DomainExamples.members(2)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        for extent in [CompletionSelectionExtent.allKnown, .allMatching] {
            XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(
                input: ApplicationExamples.input([members[0]], extent: extent))), .notPrepared(.selectionScopeMismatch))
        }
    }

    func testStaleMembershipAndStaleFullTargetBaselineReject() throws {
        let members = try DomainExamples.members(2)
        let changed = try members[1].applying(.start, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy([members[0], changed]))
        XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input(members))),
                       .notPrepared(.staleTarget(members[1].reference)))
        XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(
            input: ApplicationExamples.input([members[0]], revision: DomainExamples.changedRevision))), .notPrepared(.staleMembership))
        XCTAssertEqual(service.snapshot.members[0].state, .pending)
    }

    func testOrdinaryCompletionDoesNotSilentlyConvertSkippedOrCancelledTargets() throws {
        let pending = try DomainExamples.members(2)
        for command in [OccurrenceCommand.skip, .cancel] {
            let terminal = try pending[1].applying(command, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
            let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy([pending[0], terminal]))
            XCTAssertEqual(try service.prepare(IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input([pending[0], terminal]))),
                .notPrepared(.domain(.invalidTransition(from: terminal.state, command: .complete))))
            XCTAssertEqual(service.snapshot.members, [pending[0], terminal])
        }
    }

    func testInvalidRevisionAndDuplicateEditsRejectEntirePreparation() throws {
        let members = try DomainExamples.members(2)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        let proposal = try CompletionProposal(edits: [.init(target: members[0].reference, newRevision: DomainExamples.nextRevision),
            .init(target: members[1].reference, newRevision: members[1].revision)], fact: DomainExamples.fact(100))
        let input = CompleteOccurrencesInput(candidates: members.map(TaskTargetCandidate.occurrence), extent: .explicitTargets,
            expectedMembershipRevision: DomainExamples.taskRevision, proposal: proposal)
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: input)), .notPrepared(.domain(.unchangedRevision)))
        let duplicated = try ApplicationExamples.input([members[0], members[0]])
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: duplicated)),
                       .notPrepared(.hierarchy(.duplicateEdit(members[0].reference))))
        XCTAssertEqual(service.snapshot.members, members)
    }
}

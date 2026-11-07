import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class ApplicationDefinitionBindingTests: XCTestCase {
    private func occurrences(_ count: Int) throws -> [TaskOccurrence] {
        let definition = try DomainExamples.definition()
        return try (0..<count).map {
            try TaskOccurrence(definition: definition,
                id: .init(rawValue: DomainExamples.numberedObject($0).object.rawValue),
                revision: DomainExamples.initialRevision)
        }
    }

    private func assertRejected(_ candidate: TaskTargetCandidate, snapshot: OccurrenceHierarchy,
                                proposal: CompletionProposal, issue: PreparationIssue,
                                file: StaticString = #filePath, line: UInt = #line) {
        let ordinary = CompleteOccurrencesInput(candidates: [candidate], extent: .explicitTargets,
            expectedMembershipRevision: snapshot.membershipRevision, proposal: proposal)
        let group = CompleteGroupInput(root: candidate, expectedMembershipRevision: snapshot.membershipRevision, proposal: proposal)
        let service = CompletionPreparer(snapshot: snapshot)
        XCTAssertEqual(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: ordinary)),
                       .notPrepared(issue), file: file, line: line)
        XCTAssertEqual(service.prepare(IntentDraft<CompleteGroupAction>(input: group)),
                       .notPrepared(issue), file: file, line: line)
        XCTAssertEqual(service.snapshot, snapshot, file: file, line: line)
    }

    func testTruncatedDefinitionListCannotHideMultipleBoundExecutions() throws {
        let definition = try DomainExamples.definition()
        for count in [2, 3, 7] {
            let members = try occurrences(count)
            let snapshot = try DomainExamples.hierarchy(members)
            try assertRejected(.definition(definition, occurrences: [members[0]]), snapshot: snapshot,
                proposal: ApplicationExamples.proposal([members[0]]), issue: .selection(.ambiguousDefinition(ContractExamples.task)))
            XCTAssertEqual(snapshot.members.count, count)
            XCTAssertEqual(snapshot.members.map(\.state), Array(repeating: .pending, count: count))
        }
    }

    func testIncompleteSnapshotCannotEstablishDefinitionUniqueness() throws {
        let members = try occurrences(1)
        let definition = try DomainExamples.definition()
        for coverage in [MembershipCoverage.incomplete, .unknown] {
            let snapshot = try DomainExamples.hierarchy(members, coverage: coverage)
            try assertRejected(.definition(definition, occurrences: members), snapshot: snapshot,
                proposal: ApplicationExamples.proposal(members), issue: .insufficientCoverage(coverage))
        }
    }

    func testExplicitExecutionRemainsValidWhenDefinitionHasSeveralExecutions() throws {
        let members = try occurrences(3)
        let snapshot = try DomainExamples.hierarchy(members)
        let service = CompletionPreparer(snapshot: snapshot)
        let ordinary = try ApplicationExamples.prepared(service.prepare(
            IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input([members[1]]))))
        let group = try ApplicationExamples.prepared(service.prepare(
            IntentDraft<CompleteGroupAction>(input: ApplicationExamples.group(members[1], targets: [members[1]]))))
        XCTAssertEqual(ordinary.targets, [members[1]])
        XCTAssertEqual(group.frozen.targets, [members[1]])
        XCTAssertEqual(ordinary.preview.map { $0.occurrence.state }, [.completed])
        XCTAssertEqual(group.preview.result.hierarchy.members.map(\.state), [.pending, .completed, .pending])
        XCTAssertEqual(snapshot.members, members)
    }

    func testExplicitExecutionCanPrepareOrdinaryCompletionWithPartialCoverage() throws {
        let members = try occurrences(1)
        for coverage in [MembershipCoverage.incomplete, .unknown] {
            let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members, coverage: coverage))
            let plan = try ApplicationExamples.prepared(service.prepare(
                IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input(members))))
            XCTAssertEqual(plan.targets, members)
            XCTAssertEqual(plan.coverage, coverage)
            XCTAssertEqual(plan.preview[0].occurrence.state, .completed)
        }
    }

    func testDefinitionClaimWithConflictingBaselineIsNotReplacedSilently() throws {
        let members = try occurrences(1)
        let changed = try members[0].applying(.start, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let snapshot = try DomainExamples.hierarchy(members)
        try assertRejected(.definition(DomainExamples.definition(), occurrences: [changed]), snapshot: snapshot,
            proposal: ApplicationExamples.proposal([changed]), issue: .definitionCandidatesMismatch(ContractExamples.task))
    }

    func testDefinitionClaimOfDifferentExecutionIsNotRetargetedToKnownOne() throws {
        let members = try occurrences(2)
        let snapshot = try DomainExamples.hierarchy([members[0]])
        try assertRejected(.definition(DomainExamples.definition(), occurrences: [members[1]]), snapshot: snapshot,
            proposal: ApplicationExamples.proposal([members[1]]), issue: .definitionCandidatesMismatch(ContractExamples.task))
    }

    func testEmptyDefinitionClaimCannotBeExpandedFromBoundSnapshot() throws {
        let members = try occurrences(1)
        let snapshot = try DomainExamples.hierarchy(members)
        try assertRejected(.definition(DomainExamples.definition(), occurrences: []), snapshot: snapshot,
            proposal: ApplicationExamples.proposal(members), issue: .selection(.missingOccurrence(ContractExamples.task)))
    }

    func testClaimedOccurrenceCannotCreateMissingBoundDefinitionTarget() throws {
        let members = try occurrences(1)
        let snapshot = try DomainExamples.hierarchy([])
        try assertRejected(.definition(DomainExamples.definition(), occurrences: members), snapshot: snapshot,
            proposal: ApplicationExamples.proposal(members), issue: .selection(.missingOccurrence(ContractExamples.task)))
    }

    func testValidUniqueDefinitionPreparesBothActionsWithoutChangingSelection() throws {
        let root = try occurrences(1)[0]
        let child = try DomainExamples.occurrence(object: DomainExamples.childTask)
        let snapshot = try DomainExamples.hierarchy([root, child], edges: [(0, 1)])
        let candidate = try TaskTargetCandidate.definition(DomainExamples.definition(), occurrences: [root])
        let service = CompletionPreparer(snapshot: snapshot)
        let ordinaryInput = try CompleteOccurrencesInput(candidates: [candidate], extent: .explicitTargets,
            expectedMembershipRevision: snapshot.membershipRevision, proposal: ApplicationExamples.proposal([root]))
        let groupInput = try CompleteGroupInput(root: candidate, expectedMembershipRevision: snapshot.membershipRevision,
                                               proposal: ApplicationExamples.proposal([root, child]))
        let ordinary = try ApplicationExamples.prepared(service.prepare(IntentDraft<CompleteOccurrencesAction>(input: ordinaryInput)))
        let group = try ApplicationExamples.prepared(service.prepare(IntentDraft<CompleteGroupAction>(input: groupInput)))
        XCTAssertEqual(ordinary.targets, [root])
        XCTAssertEqual(group.frozen.targets, [root, child])
        XCTAssertEqual(group.preview.result.hierarchy.members.map(\.state), [.completed, .completed])
    }

    func testTruncatedDefinitionRejectsMixedBatchInsteadOfPreparingOtherTarget() throws {
        let members = try occurrences(3)
        let other = try DomainExamples.occurrence(object: DomainExamples.childTask)
        let snapshot = try DomainExamples.hierarchy(members + [other])
        let input = try CompleteOccurrencesInput(candidates: [.occurrence(other),
            .definition(DomainExamples.definition(), occurrences: [members[0]])], extent: .explicitTargets,
            expectedMembershipRevision: snapshot.membershipRevision, proposal: ApplicationExamples.proposal([other, members[0]]))
        XCTAssertEqual(CompletionPreparer(snapshot: snapshot).prepare(IntentDraft<CompleteOccurrencesAction>(input: input)),
                       .notPrepared(.selection(.ambiguousDefinition(ContractExamples.task))))
        XCTAssertEqual(snapshot.members.last, other)
        XCTAssertEqual(other.state, .pending)
    }
}

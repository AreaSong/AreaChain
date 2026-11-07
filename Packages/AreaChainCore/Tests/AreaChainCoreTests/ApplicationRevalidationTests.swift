import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class ApplicationRevalidationTests: XCTestCase {
    func testGroupPlanRejectsAddedMemberWithoutExpandingFrozenTargets() throws {
        let members = try DomainExamples.members(3)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try ApplicationExamples.prepared(CompletionPreparer(snapshot: original).prepare(
            IntentDraft<CompleteGroupAction>(input: ApplicationExamples.group(members[0], targets: Array(members.prefix(2))))))
        let current = try DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2)])
        XCTAssertEqual(CompletionPreparer(snapshot: current).issue(revalidating: plan), .hierarchy(.membershipChanged))
        XCTAssertEqual(plan.frozen.targets, Array(members.prefix(2)))
        XCTAssertEqual(plan.preview.result.hierarchy.members[2], members[2])
        XCTAssertEqual(current.members.map(\.state), [.pending, .pending, .pending])
    }

    func testGroupPlanRejectsStaleTargetOrLostCoverage() throws {
        let members = try DomainExamples.members(2)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try ApplicationExamples.prepared(CompletionPreparer(snapshot: original).prepare(
            IntentDraft<CompleteGroupAction>(input: ApplicationExamples.group(members[0], targets: members))))
        let changed = try members[1].applying(.start, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let stale = try DomainExamples.hierarchy([members[0], changed], edges: [(0, 1)])
        XCTAssertEqual(CompletionPreparer(snapshot: stale).issue(revalidating: plan), .hierarchy(.staleTarget(members[1].reference)))
        let unknown = try DomainExamples.hierarchy(members, edges: [(0, 1)], coverage: .unknown)
        XCTAssertEqual(CompletionPreparer(snapshot: unknown).issue(revalidating: plan), .hierarchy(.unknownCoverage))
        XCTAssertNil(CompletionPreparer(snapshot: original).issue(revalidating: plan))
    }

    func testExplicitPlanCannotRetargetWhenMemberBecomesStaleOrMembershipVersionChanges() throws {
        let members = try DomainExamples.members(2)
        let original = try DomainExamples.hierarchy(members)
        let plan = try ApplicationExamples.prepared(CompletionPreparer(snapshot: original).prepare(
            IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input([members[0]]))))
        let changed = try members[0].applying(.start, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let stale = try DomainExamples.hierarchy([changed, members[1]])
        XCTAssertEqual(CompletionPreparer(snapshot: stale).issue(revalidating: plan), .staleTarget(members[0].reference))
        let newMembership = try DomainExamples.hierarchy(members, revision: DomainExamples.changedRevision)
        XCTAssertEqual(CompletionPreparer(snapshot: newMembership).issue(revalidating: plan), .staleMembership)
        XCTAssertEqual(plan.targets, [members[0]])
        XCTAssertNil(CompletionPreparer(snapshot: original).issue(revalidating: plan))
    }

    func testAllKnownPlanRejectsChangedKnownSetEvenIfCallerReusesMembershipRevision() throws {
        let members = try DomainExamples.members(2)
        let original = try DomainExamples.hierarchy([members[0]], coverage: .incomplete)
        let plan = try ApplicationExamples.prepared(CompletionPreparer(snapshot: original).prepare(
            IntentDraft<CompleteOccurrencesAction>(input: ApplicationExamples.input([members[0]], extent: .allKnown))))
        let expanded = try DomainExamples.hierarchy(members, coverage: .incomplete)
        XCTAssertEqual(CompletionPreparer(snapshot: expanded).issue(revalidating: plan), .selectionScopeMismatch)
        XCTAssertEqual(plan.targets, [members[0]])
        XCTAssertEqual(plan.coverage, .incomplete)
    }

    func testPreparedPreviewDoesNotBecomeCurrentBaselineOrRewriteAnExistingPlan() throws {
        let members = try DomainExamples.members(1)
        let original = try DomainExamples.hierarchy(members)
        let service = CompletionPreparer(snapshot: original)
        let plan = try ApplicationExamples.prepared(service.prepare(.init(input: ApplicationExamples.input(members))))
        let hypotheticalCurrent = try DomainExamples.hierarchy(plan.preview.map(\.occurrence))
        XCTAssertEqual(CompletionPreparer(snapshot: hypotheticalCurrent).issue(revalidating: plan), .staleTarget(members[0].reference))
        XCTAssertEqual(plan.targets[0].state, .pending)
        XCTAssertEqual(plan.preview[0].occurrence.state, .completed)
        XCTAssertEqual(service.snapshot.members, members)
    }
}

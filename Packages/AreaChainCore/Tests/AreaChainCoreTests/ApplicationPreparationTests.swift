import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class ApplicationPreparationTests: XCTestCase {
    func testCatalogUsesStableVersionedDeclarationsAndDifferentEffects() throws {
        let definitions = CompletionActionCatalog.definitions
        XCTAssertEqual(definitions.map(\.contract.id), ["task.occurrence.complete", "task.occurrence.completeGroup"])
        XCTAssertEqual(definitions.map(\.contract.version), [1, 1])
        XCTAssertEqual(definitions.map(\.targetCardinality), [.oneOrMore, .one])
        XCTAssertEqual(definitions.map(\.effect), [.completeSelectedOccurrences, .completeFrozenGroup])
        XCTAssertEqual(definitions.map(\.recovery), [.conflictCheckedUndoNotImplemented, .conflictCheckedUndoNotImplemented])
        for definition in definitions {
            XCTAssertEqual(try CompletionActionCatalog.resolve(definition.contract).get(), definition)
        }
    }

    func testOrdinaryPreparationFreezesOnlyExplicitTargetsAndDoesNotCascade() throws {
        let members = try DomainExamples.members(3)
        let hierarchy = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let service = CompletionPreparer(snapshot: hierarchy)
        let plan = try ApplicationExamples.prepared(service.prepare(.init(input: ApplicationExamples.input([members[0]]))))
        XCTAssertEqual(plan.action.contract.id, "task.occurrence.complete")
        XCTAssertEqual(plan.targets, [members[0]])
        XCTAssertEqual(plan.membershipRevision, DomainExamples.taskRevision)
        XCTAssertEqual(plan.extent, .explicitTargets)
        XCTAssertEqual(plan.coverage, .complete)
        XCTAssertEqual(plan.preview.count, 1)
        XCTAssertEqual(plan.preview[0].occurrence.reference, members[0].reference)
        XCTAssertEqual(plan.preview[0].occurrence.state, .completed)
        XCTAssertEqual(plan.preview[0].occurrence.facts.map(\.command), [.complete])
        XCTAssertEqual(plan.preview[0].occurrence.facts[0].time.occurredAt, .known(try DomainExamples.instant(500)))
        XCTAssertEqual(service.snapshot, hierarchy)
        XCTAssertEqual(service.snapshot.members.map(\.state), [.pending, .pending, .pending])
    }

    func testGroupPreparationFreezesRootAndDescendantsAndReportsRetainedTerminals() throws {
        var members = try DomainExamples.members(5)
        members[2] = try members[2].applying(.complete, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        members[3] = try members[3].applying(.skip, context: DomainExamples.edit(), fact: DomainExamples.fact(200)).occurrence
        let hierarchy = try DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2), (0, 3)])
        let plan = try ApplicationExamples.prepared(CompletionPreparer(snapshot: hierarchy).prepare(
            IntentDraft<CompleteGroupAction>(input: ApplicationExamples.group(members[0], targets: Array(members.prefix(4))))))
        XCTAssertEqual(plan.action.contract.id, "task.occurrence.completeGroup")
        XCTAssertEqual(plan.frozen.targets.map(\.reference), [members[0], members[1], members[3], members[2]].map(\.reference))
        XCTAssertEqual(plan.preview.result.hierarchy.members.map(\.state), [.completed, .completed, .completed, .skipped, .pending])
        XCTAssertEqual(plan.preview.result.members[2], .retained(members[3], .skipped))
        XCTAssertEqual(plan.preview.result.members[3], .retained(members[2], .alreadyCompleted))
        XCTAssertEqual(plan.preview.result.hierarchy.members[2], members[2])
        XCTAssertEqual(plan.preview.result.hierarchy.members[4], members[4])
        XCTAssertEqual(hierarchy.members, members)
    }

    func testAlreadyCompletedPreparationDoesNotRewriteFactsOrCreateBusinessChanges() throws {
        let completed = try DomainExamples.occurrence().applying(.complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(100)).occurrence
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy([completed]))
        let plan = try ApplicationExamples.prepared(service.prepare(.init(input: ApplicationExamples.input([completed]))))
        XCTAssertEqual(plan.preview, [.noChange(completed)])
        XCTAssertEqual(plan.targets[0].facts[0].time.recordedAt, try DomainExamples.instant(100))
        XCTAssertNil(service.issue(revalidating: plan))
    }

    func testAllKnownRetainsIncompleteCoverageInsteadOfClaimingAllMatching() throws {
        let members = try DomainExamples.members(2)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members, coverage: .incomplete))
        let plan = try ApplicationExamples.prepared(service.prepare(.init(input: ApplicationExamples.input(members, extent: .allKnown))))
        XCTAssertEqual(plan.extent, .allKnown)
        XCTAssertEqual(plan.coverage, .incomplete)
        XCTAssertEqual(plan.targets, members)
        XCTAssertEqual(plan.preview.map { $0.occurrence.state }, [.completed, .completed])
    }

    func testAllMatchingRequiresClosedSnapshotAndKeepsDeclaredExtent() throws {
        let members = try DomainExamples.members(2)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        let plan = try ApplicationExamples.prepared(service.prepare(.init(input: ApplicationExamples.input(members, extent: .allMatching))))
        XCTAssertEqual(plan.extent, .allMatching)
        XCTAssertEqual(plan.coverage, .complete)
        XCTAssertEqual(Set(plan.targets.map(\.reference)), Set(members.map(\.reference)))
    }

    func testPreparationIsDeterministicAndLeavesEveryInputValueUnchanged() throws {
        let members = try DomainExamples.members(3)
        let hierarchy = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let input = try ApplicationExamples.input([members[0], members[2]])
        let draft = IntentDraft<CompleteOccurrencesAction>(input: input)
        let service = CompletionPreparer(snapshot: hierarchy)
        let first = service.prepare(draft)
        XCTAssertEqual(service.prepare(draft), first)
        XCTAssertEqual(input.candidates, [.occurrence(members[0]), .occurrence(members[2])])
        XCTAssertEqual(input.proposal.fact.recordedAt, try DomainExamples.instant(500))
        XCTAssertEqual(service.snapshot, hierarchy)
        XCTAssertEqual(service.snapshot.members, members)
        XCTAssertEqual(members.map(\.facts), [[], [], []])
    }

    func testOrdinaryAndGroupUseTheSameUnderlyingDomainCompletionForTheRoot() throws {
        let members = try DomainExamples.members(2)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members, edges: [(0, 1)]))
        let ordinary = try ApplicationExamples.prepared(service.prepare(.init(input: ApplicationExamples.input([members[0]]))))
        let group = try ApplicationExamples.prepared(service.prepare(
            IntentDraft<CompleteGroupAction>(input: ApplicationExamples.group(members[0], targets: members))))
        XCTAssertEqual(ordinary.preview[0].occurrence, group.preview.result.hierarchy.members[0])
        XCTAssertEqual(ordinary.targets.count, 1)
        XCTAssertEqual(group.frozen.targets.count, 2)
        XCTAssertEqual(ordinary.preview[0].occurrence.state, .completed)
        XCTAssertEqual(ordinary.preview[0].occurrence.facts.map(\.command), [.complete])
    }
}

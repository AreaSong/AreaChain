import CoreContracts
import Domain
import XCTest

final class DomainGroupCompletionTests: XCTestCase {
    private func edits(_ members: [TaskOccurrence]) -> [GroupCompletionEdit] {
        members.map { .init(target: $0.reference, newRevision: DomainExamples.nextRevision) }
    }

    func testCompletesRootAndDescendantsWithSingleItemRuleAndPreservesOutside() throws {
        let members = try DomainExamples.members(4)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        XCTAssertEqual(plan.targets, Array(members.prefix(3)))
        let fact = try DomainExamples.fact(500)
        let result = try plan.applying(to: original, edits: edits(Array(members.prefix(3))), fact: fact)
        guard case .changed(let changed) = result else { return XCTFail("应完成根与后代") }
        XCTAssertEqual(changed.members.count, 3)
        for index in 0..<3 {
            let expected = try members[index].applying(.complete,
                context: DomainExamples.edit(to: DomainExamples.nextRevision), fact: fact).occurrence
            XCTAssertEqual(changed.hierarchy.members[index], expected)
            XCTAssertEqual(changed.hierarchy.members[index].state, .completed)
            XCTAssertEqual(changed.hierarchy.members[index].facts.map(\.command), [.complete])
            XCTAssertEqual(changed.members[index], .changed(before: members[index], after: expected))
        }
        XCTAssertEqual(changed.hierarchy.members[3], members[3])
        XCTAssertEqual(original.members, members)
        XCTAssertEqual(plan.targets, Array(members.prefix(3)))
    }

    func testMixedTerminalStatesAreReportedAndPreservedWhileInProgressCompletes() throws {
        var members = try DomainExamples.members(5)
        let commands: [(Int, OccurrenceCommand)] = [(1, .start), (2, .complete), (3, .skip), (4, .cancel)]
        for (index, command) in commands {
            members[index] = try members[index].applying(command, context: DomainExamples.edit(),
                fact: DomainExamples.fact(100)).occurrence
        }
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1), (0, 2), (0, 3), (0, 4)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        let outcome = try plan.applying(to: original, edits: edits(Array(members.prefix(2))),
                                        fact: DomainExamples.fact(900))
        let result = outcome.result
        XCTAssertEqual(result.hierarchy.members.map(\.state), [.completed, .completed, .completed, .skipped, .cancelled])
        XCTAssertEqual(result.hierarchy.members[1].facts.map(\.command), [.start, .complete])
        XCTAssertEqual(result.members[2], .retained(members[2], .alreadyCompleted))
        XCTAssertEqual(result.members[3], .retained(members[3], .skipped))
        XCTAssertEqual(result.members[4], .retained(members[4], .cancelled))
        XCTAssertEqual(Array(result.hierarchy.members.suffix(3)), Array(members.suffix(3)))
    }

    func testAllTerminalGroupIsNoChangeWithoutRewritingTimesOrRevisions() throws {
        let pending = try DomainExamples.members(3)
        let commands: [OccurrenceCommand] = [.complete, .skip, .cancel]
        let members = try zip(pending, commands).map {
            try $0.0.applying($0.1, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        }
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1), (0, 2)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        let outcome = try plan.applying(to: original, edits: [], fact: DomainExamples.fact(9_000))
        guard case .noChange(let result) = outcome else { return XCTFail("终态组不得重复写入") }
        XCTAssertEqual(result.hierarchy, original)
        XCTAssertEqual(result.members, [.retained(members[0], .alreadyCompleted), .retained(members[1], .skipped),
                                        .retained(members[2], .cancelled)])
    }

    func testUnknownAndIncompleteCoverageRejectFreezeAndApply() throws {
        let members = try DomainExamples.members(1)
        let original = try DomainExamples.hierarchy(members)
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        for (coverage, expected) in [(MembershipCoverage.unknown, GroupCompletionError.unknownCoverage),
                                     (.incomplete, .incompleteCoverage)] {
            let partial = try DomainExamples.hierarchy(members, coverage: coverage)
            XCTAssertThrowsError(try GroupCompletionPlan.freeze(root: members[0].reference, in: partial)) {
                XCTAssertEqual($0 as? GroupCompletionError, expected)
            }
            XCTAssertThrowsError(try plan.applying(to: partial, edits: edits(members), fact: DomainExamples.fact(200))) {
                XCTAssertEqual($0 as? GroupCompletionError, expected)
            }
        }
    }

    func testMembershipRevisionAndFrozenTargetSetChangesRejectWholeGroup() throws {
        let members = try DomainExamples.members(3)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        let currents = [try DomainExamples.hierarchy(members, edges: [(0, 1)], revision: DomainExamples.nextRevision),
                        try DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2)]),
                        try DomainExamples.hierarchy(members)]
        for current in currents {
            XCTAssertThrowsError(try plan.applying(to: current, edits: edits(Array(members.prefix(2))),
                                                  fact: DomainExamples.fact(200))) {
                XCTAssertEqual($0 as? GroupCompletionError, .membershipChanged)
            }
            XCTAssertEqual(current.members, members)
        }
        XCTAssertEqual(original.members.map(\.state), [.pending, .pending, .pending])
    }

    func testSameTargetsWithDifferentInternalStructureRejectsWholeGroup() throws {
        let members = try DomainExamples.members(3)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2)])
        let current = try DomainExamples.hierarchy(members, edges: [(0, 1), (0, 2)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        XCTAssertThrowsError(try plan.applying(to: current, edits: edits(members), fact: DomainExamples.fact(200))) {
            XCTAssertEqual($0 as? GroupCompletionError, .membershipChanged)
        }
    }

    func testStaleTargetRejectsEvenWhenMembershipRevisionIsUnchanged() throws {
        let members = try DomainExamples.members(2)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        let changed = try members[1].applying(.start, context: DomainExamples.edit(), fact: DomainExamples.fact(100)).occurrence
        let current = try DomainExamples.hierarchy([members[0], changed], edges: [(0, 1)])
        XCTAssertThrowsError(try plan.applying(to: current, edits: edits(members), fact: DomainExamples.fact(200))) {
            XCTAssertEqual($0 as? GroupCompletionError, .staleTarget(members[1].reference))
        }
        XCTAssertEqual(current.members, [members[0], changed])
        XCTAssertEqual(plan.targets, members)
    }

    func testEditSetMustExactlyCoverMutableTargetsWithoutDuplicates() throws {
        let members = try DomainExamples.members(3)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        for invalid in [[], edits([members[0]]), edits(members)] {
            XCTAssertThrowsError(try plan.applying(to: original, edits: invalid, fact: DomainExamples.fact(100))) {
                XCTAssertEqual($0 as? GroupCompletionError, .targetScopeMismatch)
            }
        }
        XCTAssertThrowsError(try plan.applying(to: original, edits: edits([members[0], members[1], members[1]]),
                                              fact: DomainExamples.fact(100))) {
            XCTAssertEqual($0 as? GroupCompletionError, .duplicateEdit(members[1].reference))
        }
        XCTAssertEqual(original.members, members)
    }

    func testTerminalTargetCannotReceiveAnExtraRevision() throws {
        let completed = try DomainExamples.occurrence().applying(.complete, context: DomainExamples.edit(),
            fact: DomainExamples.fact(100)).occurrence
        let original = try DomainExamples.hierarchy([completed])
        let plan = try GroupCompletionPlan.freeze(root: completed.reference, in: original)
        XCTAssertThrowsError(try plan.applying(to: original, edits: edits([completed]), fact: DomainExamples.fact(200))) {
            XCTAssertEqual($0 as? GroupCompletionError, .targetScopeMismatch)
        }
    }

    func testLateInvalidRevisionDoesNotPublishEarlierCandidateChanges() throws {
        let members = try DomainExamples.members(2)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        let revisions = [GroupCompletionEdit(target: members[0].reference, newRevision: DomainExamples.changedRevision),
                         GroupCompletionEdit(target: members[1].reference, newRevision: members[1].revision)]
        XCTAssertThrowsError(try plan.applying(to: original, edits: revisions, fact: DomainExamples.fact(200))) {
            XCTAssertEqual($0 as? DomainValidation, .unchangedRevision)
        }
        XCTAssertEqual(original.members, members)
        XCTAssertEqual(plan.targets, members)
    }

    func testOutsideTargetChangesArePreservedAndInputOrderDoesNotChangeScope() throws {
        let members = try DomainExamples.members(3)
        let original = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let plan = try GroupCompletionPlan.freeze(root: members[0].reference, in: original)
        let outside = try members[2].applying(.cancel, context: DomainExamples.edit(), fact: DomainExamples.fact(50)).occurrence
        let current = try DomainExamples.hierarchy([outside, members[1], members[0]], edges: [(2, 1)])
        let result = try plan.applying(to: current, edits: edits([members[1], members[0]]),
                                      fact: DomainExamples.fact(200)).result
        XCTAssertEqual(result.hierarchy.members[0], outside)
        XCTAssertEqual(result.hierarchy.members.map(\.reference), [outside, members[1], members[0]].map(\.reference))
        XCTAssertEqual(result.hierarchy.members.map(\.state), [.cancelled, .completed, .completed])
    }
}

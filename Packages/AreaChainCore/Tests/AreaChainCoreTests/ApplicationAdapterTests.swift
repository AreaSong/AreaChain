import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class ApplicationAdapterTests: XCTestCase {
    func testStructuredCommandAndButtonMapToEquivalentOrdinaryPlan() throws {
        let members = try DomainExamples.members(3)
        let proposal = try ApplicationExamples.proposal([members[2], members[0]])
        let command = CommandPreparationFixture.Complete(action: CompleteOccurrencesAction.definition.contract,
            operands: [.occurrence(members[2]), .occurrence(members[0])], extent: .explicitTargets,
            revision: DomainExamples.taskRevision, proposal: proposal)
        let button = ButtonPreparationFixture.selected([members[2], members[0]], proposal: proposal)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members, edges: [(0, 1)]))
        let commandResult = service.prepare(command.draft)
        XCTAssertEqual(commandResult, service.prepare(button))
        guard case .occurrences(.prepared(let plan)) = commandResult else { return XCTFail("结构化请求应已准备") }
        XCTAssertEqual(plan.targets.map(\.reference), [members[2].reference, members[0].reference])
        XCTAssertEqual(plan.preview.map { $0.occurrence.state }, [.completed, .completed])
        XCTAssertEqual(plan.preview.map { $0.occurrence.facts.map(\.command) }, [[.complete], [.complete]])
        XCTAssertEqual(plan.extent, .explicitTargets)
    }

    func testStructuredCommandAndButtonMapToEquivalentExplicitGroupPlan() throws {
        let members = try DomainExamples.members(4)
        let proposal = try ApplicationExamples.proposal(Array(members.prefix(3)))
        let command = CommandPreparationFixture.CompleteGroup(rootOperand: .occurrence(members[0]),
            revision: DomainExamples.taskRevision, proposal: proposal)
        let button = ButtonPreparationFixture.group(members[0], proposal: proposal)
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2)]))
        let commandResult = service.prepare(command.draft)
        XCTAssertEqual(commandResult, service.prepare(button))
        guard case .group(.prepared(let plan)) = commandResult else { return XCTFail("结构化整组应已准备") }
        XCTAssertEqual(plan.frozen.root, members[0].reference)
        XCTAssertEqual(plan.frozen.targets, Array(members.prefix(3)))
        XCTAssertEqual(plan.preview.result.hierarchy.members.map(\.state), [.completed, .completed, .completed, .pending])
        XCTAssertEqual(plan.preview.result.hierarchy.members[3], members[3])
    }

    func testAdapterCannotConvertUnknownContractIntoKnownAction() throws {
        let members = try DomainExamples.members(1)
        let command = try CommandPreparationFixture.Complete(action: .init(id: "unknown.action", version: 1),
            operands: [.occurrence(members[0])], extent: .explicitTargets,
            revision: DomainExamples.taskRevision, proposal: ApplicationExamples.proposal(members))
        let service = try CompletionPreparer(snapshot: DomainExamples.hierarchy(members))
        XCTAssertEqual(service.prepare(command.draft), .occurrences(.notPrepared(.unknownAction("unknown.action"))))
        XCTAssertEqual(service.snapshot.members[0].state, .pending)
    }
}

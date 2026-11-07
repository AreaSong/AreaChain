import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class TextCommandPreparationTests: XCTestCase {
    func testExpandedSingleTargetErrorPointsToItsContextToken() throws {
        let members = try DomainExamples.members(2)
        let service = try CommandExamples.service(DomainExamples.hierarchy(members),
            context: .init(definitions: [], selected: members.map(TaskTargetCandidate.occurrence)))
        XCTAssertEqual(service.prepare("/task complete-group @selected"),
            .notPrepared(.invalidValue("target cardinality", .init(offset: 21, length: 9))))
        XCTAssertEqual(service.completion.snapshot.members, members)
    }

    func testTextReferenceConnectsASTRegistryAndOrdinaryDomainPlan() throws {
        let members = try DomainExamples.members(3)
        let snapshot = try DomainExamples.hierarchy(members, edges: [(0, 1)])
        let service = try CommandExamples.service(snapshot)
        let reference = CommandExamples.reference(members[0])
        let plan = try CommandExamples.prepared("/task complete --target=\(reference)", using: service)
        XCTAssertEqual(plan.bound.syntax.steps[0].words.map(\.value), ["task", "complete", "--target=\(reference)"])
        XCTAssertEqual(plan.bound.steps[0].registration.contract.id, "task.occurrence.complete")
        guard case .occurrences(let completion) = plan.action else { return XCTFail("应为普通完成准备") }
        XCTAssertEqual(completion.targets, [members[0]])
        XCTAssertEqual(completion.preview[0].occurrence.state, .completed)
        XCTAssertEqual(completion.preview[0].occurrence.facts.map(\.command), [.complete])
        XCTAssertEqual(completion.preview[0].occurrence.facts[0].time.recordedAt, try DomainExamples.instant(500))
        XCTAssertEqual(service.completion.snapshot.members.map(\.state), [.pending, .pending, .pending])
    }

    func testUnicodeAliasAndGroupCommandFreezeRootAndDescendants() throws {
        let members = try DomainExamples.members(4)
        let snapshot = try DomainExamples.hierarchy(members, edges: [(0, 1), (1, 2)])
        let service = try CommandExamples.service(snapshot)
        let plan = try CommandExamples.prepared("/事项 整组完成 \(CommandExamples.reference(members[0]))", using: service)
        guard case .group(let completion) = plan.action else { return XCTFail("应为整组完成准备") }
        XCTAssertEqual(completion.frozen.targets, Array(members.prefix(3)))
        XCTAssertEqual(completion.preview.result.hierarchy.members.map(\.state), [.completed, .completed, .completed, .pending])
        XCTAssertEqual(completion.preview.result.hierarchy.members[3], members[3])
    }

    func testNamedAndPositionalMultiTargetsAreCollectedByDeclaration() throws {
        let members = try DomainExamples.members(3)
        let service = try CommandExamples.service(DomainExamples.hierarchy(members))
        let source = "/task complete \(CommandExamples.reference(members[2])) --target \(CommandExamples.reference(members[0]))"
        let plan = try CommandExamples.prepared(source, using: service)
        guard case .occurrences(let completion) = plan.action else { return XCTFail("应为普通准备") }
        XCTAssertEqual(completion.targets, [members[2], members[0]])
        XCTAssertEqual(completion.preview.map { $0.occurrence.state }, [.completed, .completed])
    }

    func testQuotedCommandLikeTitleIsLiteralAndNeverASecondCommand() throws {
        let title = "/task complete | > // https://例子.测试/a"
        let definition = try CommandExamples.definition(title)
        let member = try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID, revision: DomainExamples.initialRevision)
        let service = try CommandExamples.service(DomainExamples.hierarchy([member]), context: .init(definitions: [definition]))
        let plan = try CommandExamples.prepared("/task complete '\(title)'", using: service)
        XCTAssertEqual(plan.bound.steps.count, 1)
        guard case .occurrences(let completion) = plan.action else { return XCTFail("应为字面名称准备") }
        XCTAssertEqual(completion.targets, [member])
        XCTAssertEqual(completion.preview[0].occurrence.facts.count, 1)
        XCTAssertEqual(definition.title, title)
    }

    func testQuotedContextMarkerIsNameWhileUnquotedUsesCapturedContext() throws {
        let members = try DomainExamples.members(2)
        let literal = try CommandExamples.definition("@current", object: members[1].reference.task)
        let service = try CommandExamples.service(DomainExamples.hierarchy(members),
            context: .init(definitions: [literal], current: [.occurrence(members[0])]))
        let context = try CommandExamples.prepared("/task complete @current", using: service)
        let quoted = try CommandExamples.prepared(#"/task complete --target="@current""#, using: service)
        guard case .occurrences(let captured) = context.action,
              case .occurrences(let named) = quoted.action else { return XCTFail("两种目标均应准备") }
        XCTAssertEqual(captured.targets, [members[0]])
        XCTAssertEqual(named.targets, [members[1]])
    }

    func testExactNameAmbiguityDoesNotPickFirstOrCompleteAllMatches() throws {
        let members = try DomainExamples.members(2)
        let definitions = try members.map { try CommandExamples.definition("同名", object: $0.reference.task) }
        let service = try CommandExamples.service(DomainExamples.hierarchy(members), context: .init(definitions: definitions))
        XCTAssertEqual(service.prepare("/task complete 同名"), .notPrepared(.ambiguousTarget("同名")))
        XCTAssertEqual(service.completion.snapshot.members, members)
    }

    func testDefinitionIDUsesBoundCompleteMembershipNotOneKnownExecution() throws {
        let definition = try DomainExamples.definition()
        let first = try DomainExamples.occurrence()
        let second = try TaskOccurrence(definition: definition,
            id: .init(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000009999")), revision: DomainExamples.initialRevision)
        let service = try CommandExamples.service(DomainExamples.hierarchy([first, second]),
            context: .init(definitions: [definition], selected: [.definition(definition, occurrences: [first])]))
        for suffix in [CommandExamples.object(definition), "@selected"] {
            for command in ["complete", "complete-group"] {
                XCTAssertEqual(service.prepare("/task \(command) \(suffix)"),
                    .notPrepared(.preparation(.selection(.ambiguousDefinition(ContractExamples.task)))))
            }
        }
        let explicit = try CommandExamples.prepared("/task complete \(CommandExamples.reference(second))", using: service)
        guard case .occurrences(let plan) = explicit.action else { return XCTFail("显式执行不能被一刀切拒绝") }
        XCTAssertEqual(plan.targets, [second])
    }

    func testSelectedContextPreservesMixedInapplicableTargetsWithoutPartialPlan() throws {
        let member = try DomainExamples.occurrence()
        let note = ContentObjectSnapshot(reference: .init(object: ContractExamples.note,
            revision: DomainExamples.taskRevision), kind: .note)
        let service = try CommandExamples.service(DomainExamples.hierarchy([member]),
            context: .init(definitions: [], selected: [.occurrence(member), .other(note)]))
        XCTAssertEqual(service.prepare("/task complete @selected"),
            .notPrepared(.preparation(.selection(.inapplicableObject(ContractExamples.note, .note)))))
        XCTAssertEqual(member.state, .pending)
    }

    func testCoverageExtentAndExpiredInputAreStillCheckedByPreparation() throws {
        let members = try DomainExamples.members(2)
        let snapshot = try DomainExamples.hierarchy(members, coverage: .incomplete)
        let context = CommandTargetContext(definitions: [], selected: members.map(TaskTargetCandidate.occurrence))
        let service = try CommandExamples.service(snapshot, context: context)
        let known = try CommandExamples.prepared("/task complete @selected --scope all-known", using: service)
        guard case .occurrences(let plan) = known.action else { return XCTFail("已知范围应可准备") }
        XCTAssertEqual(plan.coverage, .incomplete)
        XCTAssertEqual(plan.extent, .allKnown)
        XCTAssertEqual(service.prepare("/task complete @selected --scope all-matching"),
                       .notPrepared(.preparation(.insufficientCoverage(.incomplete))))
        let stale = try CommandExamples.service(snapshot, context: context, expected: DomainExamples.changedRevision)
        XCTAssertEqual(stale.prepare("/task complete @selected"), .notPrepared(.preparation(.staleMembership)))
    }

    func testIllegalOptionsVersionsAndPipelinesCannotPrepareOrChangeData() throws {
        let members = try DomainExamples.members(1)
        let service = try CommandExamples.service(DomainExamples.hierarchy(members),
            context: .init(definitions: [], selected: members.map(TaskTargetCandidate.occurrence)))
        for source in ["/task complete @selected --confirm", "/task complete @selected --plan tomorrow",
                       "/task complete @selected --scope=explicit --scope=all-known",
                       "/task complete-group @selected --target @selected", "/task complete --target", "/task complete ''"] {
            guard case .notPrepared = service.prepare(source) else { return XCTFail("非法输入不得准备：\(source)") }
        }
        let contract = ActionContract(id: "task.occurrence.complete", version: 2)
        XCTAssertEqual(service.prepare("/task complete @selected --version 2"),
                       .notPrepared(.preparation(.unsupportedVersion(contract, supported: 1))))
        XCTAssertEqual(service.prepare("/task complete @selected | task complete @selected"),
                       .notPrepared(.pipelineTypeMismatch(step: 1)))
        XCTAssertEqual(service.completion.snapshot.members, members)
    }

    func testInvalidMissingAndCrossLibraryReferencesNeverFallBackToCurrent() throws {
        let member = try DomainExamples.occurrence()
        let foreign = try DomainExamples.occurrence(object: .init(library: ContractExamples.otherLibrary, object: ContractExamples.task.object))
        let service = try CommandExamples.service(DomainExamples.hierarchy([member]),
            context: .init(definitions: [], current: [.occurrence(member)]))
        XCTAssertEqual(service.prepare("/task complete occ:bad"), .notPrepared(.invalidReference("occ:bad")))
        XCTAssertEqual(service.prepare("/task complete \(CommandExamples.reference(foreign))"),
            .notPrepared(.preparation(.scope(.libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary)))))
        XCTAssertEqual(service.prepare("/task complete 不存在"), .notPrepared(.missingTarget("不存在")))
        XCTAssertEqual(service.prepare("/task complete @selected"), .notPrepared(.missingContext("@selected")))
    }

    func testPrepareIsDeterministicAndSearchHelpNeverCreateCompletionPlan() throws {
        let members = try DomainExamples.members(1)
        let service = try CommandExamples.service(DomainExamples.hierarchy(members),
            context: .init(definitions: [], current: members.map(TaskTargetCandidate.occurrence)))
        XCTAssertEqual(service.prepare("task complete"), .search("task complete"))
        XCTAssertEqual(service.prepare("/"), .help(CompletionActionCatalog.definitions))
        let first = service.prepare("/task complete @current")
        XCTAssertEqual(first, service.prepare("/task complete @current"))
        XCTAssertEqual(service.completion.snapshot.members[0].facts, [])
        XCTAssertEqual(service.completion.snapshot.members[0].revision, DomainExamples.initialRevision)
    }
}

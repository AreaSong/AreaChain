import CoreContracts
import Domain
import XCTest

final class DomainOccurrenceHierarchyTests: XCTestCase {
    func testDescendantsIncludeRootAndExcludeOtherTrees() throws {
        let members = try DomainExamples.members(5)
        let hierarchy = try DomainExamples.hierarchy(members, edges: [(0, 1), (0, 2), (1, 3)])
        XCTAssertEqual(try hierarchy.descendantsIncluding(members[0].reference).map(\.reference),
                       [members[0], members[1], members[2], members[3]].map(\.reference))
        XCTAssertEqual(try hierarchy.descendantsIncluding(members[4].reference), [members[4]])
    }

    func testOccurrenceIdentityDoesNotCollapseSeparateExecutionsOfSameTask() throws {
        let first = try DomainExamples.occurrence()
        let second = try TaskOccurrence(definition: DomainExamples.definition(),
            id: .init(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000999")),
            revision: DomainExamples.initialRevision)
        let hierarchy = try DomainExamples.hierarchy([first, second], edges: [(0, 1)])
        XCTAssertEqual(try hierarchy.descendantsIncluding(first.reference), [first, second])
    }

    func testHistoricalMembershipIsIndependentOfCurrentDefinitionTree() throws {
        let members = try DomainExamples.members(3)
        let history = try DomainExamples.hierarchy(Array(members.prefix(2)), edges: [(0, 1)])
        let definitions = try members.map { try DomainExamples.definition(object: $0.reference.task) }
        let currentTemplate = try TaskHierarchy(scope: DomainExamples.scope, revision: DomainExamples.nextRevision,
            definitions: definitions, links: [.init(parent: members[0].reference.task, child: members[2].reference.task)])
        XCTAssertEqual(try currentTemplate.parent(of: members[2].reference.task), members[0].reference.task)
        XCTAssertEqual(try history.descendantsIncluding(members[0].reference), [members[0], members[1]])
        XCTAssertEqual(history.membershipRevision, DomainExamples.taskRevision)
    }

    func testRejectsDuplicateMembersAndInvalidOccurrenceEdges() throws {
        let members = try DomainExamples.members(3)
        XCTAssertThrowsError(try DomainExamples.hierarchy([members[0], members[0]])) {
            XCTAssertEqual($0 as? HierarchyValidation, .duplicateNode)
        }
        let cases: [([(Int, Int)], HierarchyValidation)] = [
            ([(0, 1), (0, 1)], .duplicateLink), ([(0, 2), (1, 2)], .multipleParents),
            ([(0, 0)], .cycle), ([(0, 1), (1, 0)], .cycle)
        ]
        for (edges, expected) in cases {
            XCTAssertThrowsError(try DomainExamples.hierarchy(members, edges: edges)) {
                XCTAssertEqual($0 as? HierarchyValidation, expected)
            }
        }
        XCTAssertThrowsError(try OccurrenceHierarchy(scope: DomainExamples.scope,
            membershipRevision: DomainExamples.taskRevision, coverage: .complete, members: [members[0]],
            links: [.init(parent: members[0].reference, child: members[1].reference)])) {
            XCTAssertEqual($0 as? HierarchyValidation, .missingEndpoint)
        }
    }

    func testCrossLibraryMembersAndLinksCannotEnterSnapshot() throws {
        let member = try DomainExamples.occurrence()
        let foreign = try DomainExamples.occurrence(object: .init(library: ContractExamples.otherLibrary,
                                                                object: ContractExamples.task.object))
        for (members, links) in [([foreign], [OccurrenceParentLink]()),
                                 ([member], [.init(parent: member.reference, child: foreign.reference)])] {
            XCTAssertThrowsError(try OccurrenceHierarchy(scope: DomainExamples.scope,
                membershipRevision: DomainExamples.taskRevision, coverage: .complete, members: members, links: links)) {
                XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: ContractExamples.library,
                                                                       actual: ContractExamples.otherLibrary))
            }
        }
    }

    func testMissingRootAndCoverageAreExplicit() throws {
        let members = try DomainExamples.members(2)
        for coverage in [MembershipCoverage.complete, .incomplete, .unknown] {
            let hierarchy = try DomainExamples.hierarchy([members[0]], coverage: coverage)
            XCTAssertEqual(hierarchy.coverage, coverage)
            XCTAssertThrowsError(try hierarchy.descendantsIncluding(members[1].reference)) {
                XCTAssertEqual($0 as? HierarchyValidation, .missingEndpoint)
            }
        }
    }

    func testBoundedDeepAndWideTraversalDoesNotLoseMembers() throws {
        let members = try DomainExamples.members(1_500)
        for edges in [(1..<members.count).map { ($0 - 1, $0) }, (1..<members.count).map { (0, $0) }] {
            let hierarchy = try DomainExamples.hierarchy(members, edges: edges)
            let descendants = try hierarchy.descendantsIncluding(members[0].reference)
            XCTAssertEqual(descendants.count, 1_500)
            XCTAssertEqual(Set(descendants.map(\.reference)), Set(members.map(\.reference)))
        }
    }
}

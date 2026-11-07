import CoreContracts
import Domain
import XCTest

final class DomainTaskHierarchyTests: XCTestCase {
    private func tree(_ edges: [(Int, Int)], count: Int = 4) throws -> TaskHierarchy {
        try TaskHierarchy(scope: DomainExamples.scope, revision: DomainExamples.taskRevision,
            definitions: (0..<count).map { try DomainExamples.definition(object: DomainExamples.numberedObject($0)) },
            links: edges.map { TaskParentLink(parent: DomainExamples.numberedObject($0.0),
                                             child: DomainExamples.numberedObject($0.1)) })
    }

    func testForestSupportsMultipleRootsAndSingleParent() throws {
        let hierarchy = try tree([(0, 1), (1, 2)])
        XCTAssertNil(try hierarchy.parent(of: DomainExamples.numberedObject(0)))
        XCTAssertNil(try hierarchy.parent(of: DomainExamples.numberedObject(3)))
        XCTAssertEqual(try hierarchy.parent(of: DomainExamples.numberedObject(2)), DomainExamples.numberedObject(1))
    }

    func testRejectsDuplicateDefinitionsAndCrossLibraryNodes() throws {
        let definition = try DomainExamples.definition()
        XCTAssertThrowsError(try TaskHierarchy(scope: DomainExamples.scope, revision: DomainExamples.taskRevision,
            definitions: [definition, definition], links: [])) { XCTAssertEqual($0 as? HierarchyValidation, .duplicateNode) }
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.task.object)
        XCTAssertThrowsError(try TaskHierarchy(scope: DomainExamples.scope, revision: DomainExamples.taskRevision,
            definitions: [DomainExamples.definition(object: foreign)], links: [])) {
            XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: ContractExamples.library,
                                                                   actual: ContractExamples.otherLibrary))
        }
    }

    func testRejectsDuplicateEdgesMultipleParentsAndCycles() throws {
        let cases: [([(Int, Int)], HierarchyValidation)] = [
            ([(0, 1), (0, 1)], .duplicateLink), ([(0, 2), (1, 2)], .multipleParents),
            ([(0, 0)], .cycle), ([(0, 1), (1, 2), (2, 0)], .cycle)
        ]
        for (edges, error) in cases {
            XCTAssertThrowsError(try tree(edges)) { XCTAssertEqual($0 as? HierarchyValidation, error) }
        }
    }

    func testRejectsMissingAndCrossLibraryEndpoints() throws {
        let node = try DomainExamples.definition()
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.task.object)
        for (child, expected) in [(DomainExamples.childTask, false), (foreign, true)] {
            XCTAssertThrowsError(try TaskHierarchy(scope: DomainExamples.scope, revision: DomainExamples.taskRevision,
                definitions: [node], links: [.init(parent: node.reference.object, child: child)])) { error in
                if expected { XCTAssertNotNil(error as? ContractViolation) }
                else { XCTAssertEqual(error as? HierarchyValidation, .missingEndpoint) }
            }
        }
    }

    func testReparentingIsVersionedAndDoesNotModifyOriginal() throws {
        let original = try tree([(0, 1), (1, 2)])
        let context = HierarchyEditContext(expectedRevision: DomainExamples.taskRevision,
                                           newRevision: DomainExamples.changedRevision)
        let changed = try original.reparenting(DomainExamples.numberedObject(2),
                                               to: DomainExamples.numberedObject(3), context: context)
        XCTAssertEqual(try changed.parent(of: DomainExamples.numberedObject(2)), DomainExamples.numberedObject(3))
        XCTAssertEqual(try original.parent(of: DomainExamples.numberedObject(2)), DomainExamples.numberedObject(1))
        XCTAssertEqual(changed.revision, DomainExamples.changedRevision)
        let detached = try original.reparenting(DomainExamples.numberedObject(2), to: nil, context: context)
        XCTAssertNil(try detached.parent(of: DomainExamples.numberedObject(2)))
        XCTAssertThrowsError(try original.reparenting(DomainExamples.numberedObject(0),
            to: DomainExamples.numberedObject(2), context: context)) { XCTAssertEqual($0 as? HierarchyValidation, .cycle) }
    }

    func testReparentingNoChangeAndRevisionConflicts() throws {
        let original = try tree([(0, 1)])
        let unchanged = HierarchyEditContext(expectedRevision: DomainExamples.taskRevision,
                                             newRevision: DomainExamples.taskRevision)
        XCTAssertEqual(try original.reparenting(DomainExamples.numberedObject(1),
            to: DomainExamples.numberedObject(0), context: unchanged), original)
        XCTAssertThrowsError(try original.reparenting(DomainExamples.numberedObject(1), to: nil,
            context: unchanged)) { XCTAssertEqual($0 as? DomainValidation, .unchangedRevision) }
        XCTAssertThrowsError(try original.reparenting(DomainExamples.numberedObject(1), to: nil,
            context: .init(expectedRevision: DomainExamples.initialRevision,
                           newRevision: DomainExamples.changedRevision))) { XCTAssertEqual($0 as? DomainValidation, .staleRevision) }
        XCTAssertThrowsError(try original.parent(of: DomainExamples.numberedObject(99))) {
            XCTAssertEqual($0 as? HierarchyValidation, .missingEndpoint)
        }
    }

    func testBoundedDeepAndWideForestsAndDeepCycle() throws {
        let count = 1_500
        let chain = (1..<count).map { ($0 - 1, $0) }
        XCTAssertEqual(try tree(chain, count: count).links.count, count - 1)
        XCTAssertEqual(try tree((1..<count).map { (0, $0) }, count: count).links.count, count - 1)
        XCTAssertThrowsError(try tree(chain + [(count - 1, 0)], count: count)) {
            XCTAssertEqual($0 as? HierarchyValidation, .cycle)
        }
    }
}

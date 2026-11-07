import CoreContracts
import XCTest

final class ReferenceContractTests: XCTestCase {
    func testBoundScopeAcceptsItsLibraryAndRejectsCrossLibraryReference() throws {
        let scope = LibraryScope(library: ContractExamples.library)
        XCTAssertNoThrow(try scope.validate(ContractExamples.note))
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.note.object)
        XCTAssertThrowsError(try scope.validate(foreign)) { error in
            XCTAssertEqual(error as? ContractViolation,
                           .libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary))
        }
    }

    func testCurrentAndFixedContentReferencesAreDifferentChoices() {
        let object = ContractExamples.resource
        let fixed = ContentReference.fixed(.init(object: object, contentRevision: ContractExamples.revision))
        let current = ContentReference.current(object)
        XCTAssertNotEqual(fixed, current)
        XCTAssertEqual(fixed.object, object)
        XCTAssertEqual(current.object, object)
    }

    func testFixedVersionRetainsOriginalRevisionWhenAnotherVersionIsReferenced() {
        let first = ContentVersionRef(object: ContractExamples.resource, contentRevision: ContractExamples.revision)
        let next = ContentVersionRef(object: ContractExamples.resource, contentRevision: ContractExamples.nextRevision)
        XCTAssertNotEqual(first, next)
        XCTAssertEqual(first.contentRevision.rawValue,
                       ContractExamples.uuid("00000000-0000-4000-8000-000000000020"))
        XCTAssertEqual(first.object, next.object)
    }

    func testTwoUseLocationsHaveTwoRelationsToTheSameResourceVersion() throws {
        let target = ContentReference.fixed(.init(object: ContractExamples.resource,
                                                  contentRevision: ContractExamples.revision))
        let note = try RelationRef(
            id: RelationID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000050")),
            source: .init(owner: ContractExamples.note, position: .object), target: target
        )
        let task = try RelationRef(
            id: RelationID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000051")),
            source: .init(owner: ContractExamples.task, position: .object), target: target
        )
        XCTAssertNotEqual(note.id, task.id)
        XCTAssertNotEqual(note.source, task.source)
        XCTAssertEqual(note.target, task.target)
        XCTAssertEqual(note.target.object.object.rawValue,
                       ContractExamples.uuid("00000000-0000-4000-8000-000000000012"))
    }

    func testRelationRejectsForeignCurrentAndFixedTargets() {
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.resource.object)
        let targets: [ContentReference] = [
            .current(foreign), .fixed(.init(object: foreign, contentRevision: ContractExamples.revision))
        ]
        for target in targets {
            XCTAssertThrowsError(try RelationRef(id: .fresh(),
                source: .init(owner: ContractExamples.note, position: .object), target: target)) { error in
                XCTAssertEqual(error as? ContractViolation,
                    .libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary))
            }
        }
    }

    func testTwoPositionsInOneBodyRemainDistinctReferencesToOneResource() throws {
        let target = ContentReference.current(ContractExamples.resource)
        let block = BodyBlockID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000063"))
        let first = try RelationRef(id: .fresh(),
            source: .init(owner: ContractExamples.note, position: .object), target: target)
        let second = try RelationRef(id: .fresh(),
            source: .init(owner: ContractExamples.note, position: .block(block)), target: target)
        XCTAssertEqual(first.source.owner, second.source.owner)
        XCTAssertNotEqual(first.source.position, second.source.position)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.target, second.target)
    }

    func testTableLocationUsesStableRowAndColumnIdentity() {
        let block = BodyBlockID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000060"))
        let row = TableRowID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000061"))
        let column = TableColumnID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000062"))
        let first = BodyLocation(owner: ContractExamples.note, position: .tableCell(block: block, row: row, column: column))
        let other = BodyLocation(owner: ContractExamples.note,
            position: .tableCell(block: block, row: .fresh(), column: column))
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(first.position, .tableCell(block: block, row: row, column: column))
    }

    func testCreateAndRevisionConditionsRemainDistinct() {
        let revision = ObjectRevision(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000070"))
        let current = ObjectRevisionRef(object: ContractExamples.note, revision: revision)
        XCTAssertNotEqual(ExpectedState.absent(ContractExamples.note), .revision(current))
    }
}

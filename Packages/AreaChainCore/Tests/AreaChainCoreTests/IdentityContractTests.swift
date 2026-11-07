import CoreContracts
import Foundation
import XCTest

final class IdentityContractTests: XCTestCase {
    func testIdentityParsesExactUUIDWithoutUsingContentAsIdentity() throws {
        let input = "76B28EC1-F6A1-4A4B-9D77-85DE237139A0"
        let id = try ObjectID(validating: input)
        XCTAssertEqual(id.rawValue, UUID(uuidString: input))
        XCTAssertThrowsError(try ObjectID(validating: "记录标题")) { error in
            XCTAssertEqual(error as? ContractViolation, .invalidIdentity)
        }
    }

    func testEmptyMalformedAndPaddedIdentityInputsAreRejected() {
        let valid = "76B28EC1-F6A1-4A4B-9D77-85DE237139A0"
        let inputs = ["", " ", "\n", "\(valid) ", " \(valid)", "\(valid)\n",
                      "76B28EC1F6A14A4B9D7785DE237139A0", "76B28EC1-F6A1-4A4B-9D77-85DE237139AZ"]
        for input in inputs {
            XCTAssertThrowsError(try ObjectID(validating: input)) { error in
                XCTAssertEqual(error as? ContractViolation, .invalidIdentity)
            }
        }
    }

    func testIdentityTagsAreDistinctTypesEvenWithTheSameRawUUID() {
        let types: [Any.Type] = [LibraryID.self, ObjectID.self, ObjectRevision.self,
            ContentRevision.self, OccurrenceID.self, RelationID.self, InvocationID.self,
            CommitRequestID.self, CommitID.self, BodyBlockID.self, TableRowID.self, TableColumnID.self]
        XCTAssertEqual(Set(types.map(ObjectIdentifier.init)).count, 12)
    }

    func testReconstructedIdentityKeepsEqualityAndHashing() throws {
        let expected = ContractExamples.note.object
        let reconstructed = try ObjectID(validating: "00000000-0000-4000-8000-000000000010")
        XCTAssertEqual(expected, reconstructed)
        XCTAssertEqual(Set([expected, reconstructed]).count, 1)
    }

    func testMetadataDoesNotEnterObjectOrOccurrenceReferences() {
        let original = ContractExamples.task
        let sameObjectAfterRename = ObjectRef(library: ContractExamples.library, object: original.object)
        let occurrence = OccurrenceID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000040"))
        let beforeRescheduling = OccurrenceRef(task: original, occurrence: occurrence)
        let afterRescheduling = OccurrenceRef(task: sameObjectAfterRename, occurrence: occurrence)
        XCTAssertEqual(sameObjectAfterRename, original)
        XCTAssertEqual(afterRescheduling, beforeRescheduling)
    }

    func testCopyWithNewObjectIdentityDoesNotAliasOriginal() {
        let original = ContractExamples.note
        let copy = ObjectRef(library: original.library, object: .fresh())
        XCTAssertNotEqual(copy, original)
        XCTAssertEqual(copy.library, original.library)
        XCTAssertEqual(Set([original, copy]).count, 2)
    }

    func testSameObjectUUIDInDifferentLibrariesIsNotTheSameReference() {
        let original = ContractExamples.note
        let other = ObjectRef(library: ContractExamples.otherLibrary, object: original.object)
        XCTAssertNotEqual(original, other)
        XCTAssertEqual(Set([original, other]).count, 2)
    }
}

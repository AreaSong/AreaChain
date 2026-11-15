import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ImageEditInputTests: XCTestCase {
    func testExplicitTargetsAndEncodingKeepTheCompleteFrozenDefinition() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store)
        let copy = try ImageEditExamples.input(source), update = try ImageEditExamples.input(source, copy: false)
        XCTAssertNotEqual(copy.target.metadata.reference.object, source.metadata.reference.object)
        XCTAssertEqual(update.target.metadata.reference.object, source.metadata.reference.object)
        XCTAssertEqual(copy.encoding, .png); XCTAssertEqual(copy.encoding.mediaType, "image/png")
        XCTAssertEqual(update.definition.source, source.content.reference)
        XCTAssertEqual(update.definition.operations.count, 2)
        XCTAssertEqual(update.target.metadata.createdAt, source.metadata.createdAt)
    }
    func testCopyCannotReuseTheSourceIdentityAndUpdateCannotLieAboutBaseline() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source, copy: false)
        XCTAssertThrowsError(try ImageEditPreparationInput(reference: input.reference, definition: input.definition, encoding: .png,
            target: .createCopy(metadata: input.target.metadata, version: input.target.version),
            filename: input.filename, renderEvidence: input.renderEvidence))
        XCTAssertThrowsError(try ImageEditPreparationInput(reference: input.reference, definition: input.definition, encoding: .png,
            target: .updateExisting(baseline: source, metadata: input.target.metadata, version: source.content.reference),
            filename: input.filename, renderEvidence: input.renderEvidence))
    }
}

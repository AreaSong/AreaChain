import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ImageEditPersistenceLifecycleTests: XCTestCase {
    func testPreparedCopyReopensPublishesOriginalRequestAndResolvesLineageByExactOutputVersion() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let source = try ImageEditExamples.source(first), input = try ImageEditExamples.input(source), encoded = ImageEditExamples.Source()
        let prepared = try ImageEditExamples.prepared(first.prepareImageEdit(input, bytes: encoded))
        XCTAssertEqual(prepared.input, input); XCTAssertNil(prepared.publication)
        XCTAssertNil(try first.readResource(input.target.metadata.reference.object))
        XCTAssertEqual(try first.readImageEditOutput(input.target.version), prepared)
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let restored = try XCTUnwrap(reopened.readImageEdit(input.reference))
        XCTAssertEqual(restored, prepared)
        XCTAssertEqual(try reopened.listImageEdits(limit: 10, after: nil).items, [prepared])
        let held = try reopened.openImageEditOutput(input.reference)
        XCTAssertEqual(try held.source.read(offset: 0, maximumByteCount: 100), encoded.data)
        let saved = try ResourceExamples.output(reopened.publishImageEdit(input.reference))
        XCTAssertEqual(saved.metadata, input.target.metadata); XCTAssertEqual(saved.content.reference, input.target.version)
        XCTAssertEqual(try ResourceExamples.output(reopened.publishImageEdit(input.reference)), saved)
        let lineage = try XCTUnwrap(reopened.readImageEditOutput(saved.content.reference))
        XCTAssertEqual(lineage.input.definition.source, source.content.reference)
        XCTAssertEqual(lineage.input.definition, input.definition); XCTAssertEqual(lineage.input.renderEvidence, input.renderEvidence)
        XCTAssertEqual(lineage.input.encoding, .png); XCTAssertEqual(lineage.request, prepared.request)
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(reopened.resolveImageEdit(input.reference))), saved)
        XCTAssertEqual(try reopened.readResource(source.metadata.reference.object), source)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 2)
    }
    func testRepeatedPreparationDoesNotReadReplacementBytesOrReplaceTheFrozenInput() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        let original = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        let poison = ImageEditExamples.Source(poison: true)
        XCTAssertEqual(try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: poison)), original)
        XCTAssertEqual(poison.reads, 0)
        let changed = try ImageEditPreparationInput(reference: input.reference, definition: input.definition, encoding: input.encoding,
            target: input.target, filename: "different.png", renderEvidence: input.renderEvidence)
        XCTAssertEqual(try store.prepareImageEdit(changed, bytes: poison), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(poison.reads, 0); XCTAssertEqual(try store.readImageEdit(input.reference), original)
    }
}

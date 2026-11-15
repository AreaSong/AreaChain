import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ImageEditFailureTests: XCTestCase {
    func testExternalResourceCASChangeRejectsTheOriginalUpdateAndKeepsPreparedBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source, copy: false), encoded = ImageEditExamples.Source()
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: encoded))
        let old = source.metadata
        let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()), name: "External title",
            notes: old.notes, createdAt: old.createdAt, modifiedAt: DomainExamples.instant(30))
        let remote = try ResourceExamples.output(other.commitResource(.init(reference: RecordPersistenceExamples.request(DomainExamples.scope.library),
            mutation: .edit(.init(metadata: metadata, expectedRevision: old.reference.revision, content: source.content)))))
        XCTAssertEqual(try store.publishImageEdit(input.reference), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.readResource(old.reference.object), remote)
        XCTAssertEqual(try store.readImageEdit(input.reference), prepared)
        let retained = try store.openImageEditOutput(input.reference)
        XCTAssertEqual(try retained.source.read(offset: 0, maximumByteCount: 100), encoded.data)
    }
    func testPrepareRegistrationFailureDoesNotPromiseRecoveryAndRetryKeepsOriginalInput() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source), bytes = ImageEditExamples.Source()
        try fixture.sql("CREATE TRIGGER fail_image_prepare BEFORE INSERT ON resource_outputs BEGIN SELECT RAISE(ABORT,'fixture'); END")
        XCTAssertThrowsError(try store.prepareImageEdit(input, bytes: bytes))
        XCTAssertNil(try store.readImageEdit(input.reference)); XCTAssertNil(try store.readResource(input.target.version.object))
        try fixture.sql("DROP TRIGGER fail_image_prepare")
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: bytes))
        XCTAssertEqual(prepared.input, input)
        XCTAssertEqual(try ResourceExamples.output(store.publishImageEdit(input.reference)).content.reference, input.target.version)
    }
    func testPublishFailureRollsBackResourceAndResultButRetainsTheDurablePreparation() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        try fixture.sql("CREATE TRIGGER fail_image_result BEFORE INSERT ON requests BEGIN SELECT RAISE(ABORT,'fixture'); END")
        XCTAssertThrowsError(try store.publishImageEdit(input.reference))
        XCTAssertEqual(try store.readImageEdit(input.reference), prepared)
        XCTAssertNil(try store.readResource(input.target.version.object)); XCTAssertNil(try store.resolveImageEdit(input.reference))
        try fixture.sql("DROP TRIGGER fail_image_result")
        XCTAssertEqual(try ResourceExamples.output(store.publishImageEdit(input.reference)).metadata, input.target.metadata)
    }
    func testCommitFeedbackLossCloseAndReopenResolveTheOriginalResultWithoutAnotherObject() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        _ = try store.prepareImageEdit(input, bytes: ImageEditExamples.Source())
        _ = try store.publishImageEdit(input.reference)
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let receipt = try XCTUnwrap(reopened.resolveImageEdit(input.reference))
        let original = try ResourceExamples.output(receipt)
        XCTAssertEqual(try ResourceExamples.output(reopened.publishImageEdit(input.reference)), original)
        XCTAssertEqual(try reopened.readImageEditOutput(input.target.version)?.input, input)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 2)
    }
    func testPublishedFactsSurviveMissingOutputBytesWithoutMasqueradingAsReadyBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        _ = try store.prepareImageEdit(input, bytes: ImageEditExamples.Source())
        let output = try ResourceExamples.output(store.publishImageEdit(input.reference))
        try FileManager.default.removeItem(at: ResourceExamples.blob(fixture, output.content))
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(store.resolveImageEdit(input.reference))), output)
        XCTAssertEqual(try ResourceExamples.output(store.publishImageEdit(input.reference)), output)
        XCTAssertNotNil(try store.readImageEditOutput(output.content.reference)?.publication)
        XCTAssertThrowsError(try store.openImageEditOutput(input.reference))
        let poison = ImageEditExamples.Source(poison: true)
        XCTAssertThrowsError(try store.prepareImageEdit(input, bytes: poison)); XCTAssertEqual(poison.reads, 0)
        XCTAssertEqual(try store.readResource(source.metadata.reference.object), source)
    }
    func testPreparedOutputDoesNotDependOnTheOriginalSourceBlobStillBeingAvailable() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        _ = try store.prepareImageEdit(input, bytes: ImageEditExamples.Source())
        try FileManager.default.removeItem(at: ResourceExamples.blob(fixture, source.content))
        let output = try ResourceExamples.output(store.publishImageEdit(input.reference))
        XCTAssertEqual(try store.readImageEditOutput(output.content.reference)?.input.definition.source, source.content.reference)
        XCTAssertThrowsError(try store.openResourceVersion(source.content.reference))
        XCTAssertEqual(try store.openImageEditOutput(input.reference).content, output.content)
    }
    func testSameRequestDifferentPlanIsRejectedEvenWhenItsResourcePayloadAndOutputBytesWouldMatch() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), base = try ImageEditExamples.input(source)
        let empty = try ImageEditDefinition(source: base.definition.source, originalSize: .init(width: 4, height: 3), operations: [])
        let rotated = try ImageEditDefinition(source: base.definition.source, originalSize: empty.originalSize,
            operations: Array(repeating: .rotateClockwise90, count: 4))
        let first = try ImageEditPreparationInput(reference: base.reference, definition: empty, encoding: .png, target: base.target,
            filename: base.filename, renderEvidence: base.renderEvidence)
        let changed = try ImageEditPreparationInput(reference: base.reference, definition: rotated, encoding: .png, target: base.target,
            filename: base.filename, renderEvidence: base.renderEvidence)
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(first, bytes: ImageEditExamples.Source()))
        let poison = ImageEditExamples.Source(poison: true)
        XCTAssertEqual(try store.prepareImageEdit(changed, bytes: poison), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(poison.reads, 0); XCTAssertEqual(try store.readImageEdit(base.reference), prepared)
    }
}

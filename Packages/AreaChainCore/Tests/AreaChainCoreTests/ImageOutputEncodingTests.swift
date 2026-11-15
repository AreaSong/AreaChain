import ApplicationCore
import Domain
import Foundation
import LocalData
import TaskStoreCoding
import XCTest

final class ImageOutputEncodingTests: XCTestCase {
    func testJPEGRequiresFiniteQualityAndAnExplicitOpaqueBackground() throws {
        for quality in [Double.nan, .infinity, -.infinity, -0.01, 1.01] {
            XCTAssertThrowsError(try ImageJPEGEncoding(quality: quality, background: color()))
        }
        XCTAssertThrowsError(try ImageJPEGEncoding(quality: 0.5, background: .init(red: 0, green: 0, blue: 0, alpha: 254)))
        for quality in [0.0, 0.5, 1.0] {
            let format = ImageOutputEncoding.jpeg(try .init(quality: quality, background: color()))
            XCTAssertEqual(format.mediaType, "image/jpeg"); XCTAssertEqual(format.fileExtension, "jpeg")
        }
        XCTAssertNil(ImageOutputEncoding(rawValue: "jpeg")); XCTAssertEqual(ImageOutputEncoding(rawValue: "png"), .png)
    }
    func testPNGCanonicalRemainsUnchangedAndJPEGParametersRoundTripExactly() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let base = try ImageEditExamples.input(ImageEditExamples.source(store))
        let original = try ImageEditJournalCoding.encode(base)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        XCTAssertEqual(object["encoding"] as? String, "png"); XCTAssertNil(object["jpeg"])
        let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(legacy, original); XCTAssertEqual(try ImageEditJournalCoding.encode(ImageEditJournalCoding.input(from: legacy)), original)
        let input = try replacing(base, encoding: .jpeg(.init(quality: 0.731, background: color())))
        let bytes = try ImageEditJournalCoding.encode(input)
        XCTAssertEqual(try ImageEditJournalCoding.input(from: bytes), input)
        for key in ["quality", "background"] {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            var jpeg = try XCTUnwrap(json["jpeg"] as? [String: Any]); jpeg.removeValue(forKey: key); json["jpeg"] = jpeg
            XCTAssertThrowsError(try ImageEditJournalCoding.input(from: JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])))
        }
    }
    func testSameRequestCannotChangeJPEGQualityOrBackgroundEvenWhenBytesAreTheSame() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let base = try ImageEditExamples.input(ImageEditExamples.source(store))
        let input = try replacing(base, encoding: .jpeg(.init(quality: 0.8, background: color())))
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        for format in [ImageOutputEncoding.jpeg(try .init(quality: 0.9, background: color())),
                       .jpeg(try .init(quality: 0.8, background: .init(red: 1, green: 2, blue: 4, alpha: 255))), .png] {
            let changed = try replacing(input, encoding: format), poison = ImageEditExamples.Source(poison: true)
            XCTAssertNotEqual(input, changed)
            XCTAssertNotEqual(try ImageEditJournalCoding.encode(input), try ImageEditJournalCoding.encode(changed))
            XCTAssertEqual(try store.prepareImageEdit(changed, bytes: poison), .rejected(.requestIdentityMismatch))
            XCTAssertEqual(poison.reads, 0)
        }
        XCTAssertEqual(try store.readImageEdit(input.reference), prepared)
    }
    func testJPEGPreparationReopensAndPublishesOriginalBytesAndEncodingWithoutReplacementReads() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let source = try ImageEditExamples.source(store), base = try ImageEditExamples.input(source)
        let input = try replacing(base, encoding: .jpeg(.init(quality: 0.6, background: color())))
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source("encoded JPEG fixture")))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let poison = ImageEditExamples.Source(poison: true)
        XCTAssertEqual(try ImageEditExamples.prepared(reopened.prepareImageEdit(input, bytes: poison)), prepared)
        XCTAssertEqual(poison.reads, 0)
        let output = try ResourceExamples.output(reopened.publishImageEdit(input.reference))
        XCTAssertEqual(output.content.mediaType, "image/jpeg")
        XCTAssertEqual(try reopened.readImageEditOutput(output.content.reference)?.input, input)
        XCTAssertEqual(try reopened.openResource(.fixed(output.content.reference)).bytes, Data("encoded JPEG fixture".utf8))
        XCTAssertEqual(try reopened.readResource(source.metadata.reference.object), source)
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(reopened.resolveImageEdit(input.reference))), output)
    }
    func testUnparsedJPEGControlsSurviveDraftReopenWithoutEncodingOrPublication() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        let fields: [ImageEditDraftField: String] = [.format: "jpeg", .jpegQuality: " 0.7 unfinished ", .jpegBackground: "12,34,\n中文"]
        let body = try ImageEditDraftBody(baseline: source, definition: input.definition,
            history: .init(publishedOperations: [], undoOperations: [], redoOperations: []), generation: UUID(),
            publishedGeneration: UUID(), fields: .init(fields), command: nil)
        let snapshot = try ImageEditDraftSnapshot(reference: .init(library: input.reference.library, draft: .fresh()), revision: .fresh(), body: body)
        XCTAssertEqual(try store.saveImageEditDraft(snapshot, expectedRevision: nil), .saved(snapshot))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let restored = try XCTUnwrap(reopened.readImageEditDraft(snapshot.reference))
        XCTAssertEqual(restored, snapshot)
        for (field, value) in fields { XCTAssertTrue(try XCTUnwrap(restored.body.fields.values[field]).utf8.elementsEqual(value.utf8)) }
        XCTAssertEqual(try reopened.listImageEdits(limit: 10).items, [])
        XCTAssertEqual(try reopened.readResource(source.metadata.reference.object), source)
    }
    private func color() -> ImageRGBA8 { .init(red: 1, green: 2, blue: 3, alpha: 255) }
    private func replacing(_ base: ImageEditPreparationInput, encoding: ImageOutputEncoding) throws -> ImageEditPreparationInput {
        try .init(reference: base.reference, definition: base.definition, encoding: encoding, target: base.target,
            filename: base.filename, renderEvidence: base.renderEvidence, draftStamp: base.draftStamp)
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import TaskStoreCoding
import XCTest

final class ImageEditCodecAndIdentityTests: XCTestCase {
    func testAllFiveOperationsEvidenceAndLiteralTextRoundTripCanonically() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), base = try ImageEditExamples.input(source)
        let black = ImageRGBA8(red: 0, green: 0, blue: 0, alpha: 255)
        let operations: [ImageEditOperation] = [.crop(try .init(x: 0, y: 0, width: 80, height: 70)), .rotateClockwise90,
            .text(try .init(text: "e\u{301} /task raw", rect: .init(x: 1, y: 2, width: 60, height: 25),
                fontPostScriptName: "Menlo-Regular", fontSize: 12, color: black)),
            .arrow(try .init(start: .init(x: 10, y: 50), end: .init(x: 60, y: 50), strokeWidth: 2, headLength: 8, headWidth: 10, color: black)),
            .redact(.init(rect: try .init(x: 0, y: 70, width: 70, height: 10), red: 7, green: 9, blue: 11))]
        let definition = try ImageEditDefinition(source: source.content.reference, originalSize: .init(width: 100, height: 100), operations: operations)
        let input = try ImageEditPreparationInput(reference: base.reference, definition: definition, encoding: .png, target: base.target,
            filename: "own-literal.png", renderEvidence: .init(originalOrientation: 6, workingPixelFormat: "sRGB8-premultiplied-RGBA",
                actualFontPostScriptNames: ["Menlo-Regular"], rendererIdentifier: "own-test-renderer", rendererRevision: 2))
        let bytes = try ImageEditJournalCoding.encode(input)
        XCTAssertEqual(try ImageEditJournalCoding.input(from: bytes), input)
        XCTAssertEqual(try ImageEditJournalCoding.encode(ImageEditJournalCoding.input(from: bytes)), bytes)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var plan = try XCTUnwrap(object["definition"] as? [String: Any]); plan["outputWidth"] = 999; object["definition"] = plan
        XCTAssertThrowsError(try ImageEditJournalCoding.input(from: JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])))
    }
    func testCaptureAndImagePurposesCannotShareAnOutputVersionOrTreatOtherPurposeAsUnknown() throws {
        for imageFirst in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let source = try ImageEditExamples.source(store), baseImage = try ImageEditExamples.input(source), baseCapture = try CaptureExamples.input(index: 1)
            XCTAssertNotEqual(baseCapture.metadata.reference.object, source.metadata.reference.object)
            let capture = imageFirst ? try CapturedImportInput(reference: baseCapture.reference, metadata: baseImage.target.metadata,
                version: baseImage.target.version, filename: baseCapture.filename, mediaType: baseCapture.mediaType, capture: baseCapture.capture) : baseCapture
            let image = imageFirst ? baseImage : try ImageEditPreparationInput(reference: baseImage.reference, definition: baseImage.definition,
                encoding: .png, target: .createCopy(metadata: capture.metadata, version: capture.version), filename: baseImage.filename,
                renderEvidence: baseImage.renderEvidence)
            if imageFirst {
                _ = try store.prepareImageEdit(image, bytes: ImageEditExamples.Source())
                let poison = CaptureExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareCapturedImport(capture, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0)
                XCTAssertEqual(try store.resolveCapturedImport(image.reference), .rejected(.requestIdentityMismatch))
            } else {
                _ = try store.prepareCapturedImport(capture, bytes: CaptureExamples.Source())
                let poison = ImageEditExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareImageEdit(image, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0)
                XCTAssertEqual(try store.resolveImageEdit(capture.reference), .rejected(.requestIdentityMismatch))
            }
        }
    }
    func testPreparedResourceIdentityRejectsTaskClaimAndDoesNotFallBackToNilResolve() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        _ = try store.prepareImageEdit(input, bytes: ImageEditExamples.Source())
        let task = try TaskAggregateExamples.snapshot()
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(task), reference: input.reference)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolve(input.reference), .rejected(.requestIdentityMismatch))
        XCTAssertNil(try store.readTask(task.occurrence.reference))
        XCTAssertEqual(try ResourceExamples.output(store.publishImageEdit(input.reference)).content.reference, input.target.version)
    }
    func testSameRequestCanonicalEquivalentTextStillHasDifferentLiteralPayload() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), base = try ImageEditExamples.input(source)
        func input(_ text: String) throws -> ImageEditPreparationInput {
            let operation = try ImageTextOverlay(text: text, rect: .init(x: 0, y: 0, width: 40, height: 20),
                fontPostScriptName: "Menlo-Regular", fontSize: 12, color: .init(red: 0, green: 0, blue: 0, alpha: 255))
            let definition = try ImageEditDefinition(source: source.content.reference, originalSize: .init(width: 40, height: 20),
                operations: [.text(operation)])
            return try .init(reference: base.reference, definition: definition, encoding: .png, target: base.target,
                filename: base.filename, renderEvidence: base.renderEvidence)
        }
        let first = try input("é"), second = try input("e\u{301}")
        XCTAssertNotEqual(first, second)
        _ = try store.prepareImageEdit(first, bytes: ImageEditExamples.Source())
        let poison = ImageEditExamples.Source(poison: true)
        XCTAssertEqual(try store.prepareImageEdit(second, bytes: poison), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(poison.reads, 0)
    }
}

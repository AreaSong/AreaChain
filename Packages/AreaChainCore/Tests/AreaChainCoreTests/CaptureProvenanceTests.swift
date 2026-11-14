import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class CaptureProvenanceTests: XCTestCase {
    func testMixedDensityFactsBelongToLogicalVersionsNotDeduplicatedBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let first = try CaptureExamples.input(), original = try CaptureExamples.prepared(store.prepareCapturedImport(first, bytes: CaptureExamples.Source()))
        let secondBase = try CaptureExamples.input(index: 1)
        let changed = try CaptureProvenance(mode: .region, capturedAt: DomainExamples.instant(30), pixelWidth: first.capture.pixelWidth,
            pixelHeight: first.capture.pixelHeight, pieces: first.capture.pieces, outputPixelsPerPoint: 2)
        let second = try CapturedImportInput(reference: secondBase.reference, metadata: secondBase.metadata, version: secondBase.version,
            filename: secondBase.filename, mediaType: secondBase.mediaType, capture: changed)
        let other = try CaptureExamples.prepared(store.prepareCapturedImport(second, bytes: CaptureExamples.Source()))
        let left = try CaptureExamples.content(original), right = try CaptureExamples.content(other)
        XCTAssertEqual(left.digest, right.digest); XCTAssertNotEqual(left.capture, right.capture)
        XCTAssertNotEqual(left.reference.object, right.reference.object)
        XCTAssertEqual(left.capture?.pieces.map(\.sourceScaleX), [1, 2])
        XCTAssertEqual(left.capture?.pieces.map { $0.sourceToOutput.a }, [2, 1])
        XCTAssertEqual(left.capture?.outputPixelsPerPoint, 2)
        let page = try store.listCapturedImports(limit: 1), next = try XCTUnwrap(page.next)
        let following = try store.listCapturedImports(limit: 1, after: next)
        let references = (page.items + following.items).map(\.reference)
        XCTAssertEqual(references.count, 2); XCTAssertEqual(Set(references), Set([first.reference, second.reference]))
        XCTAssertNotEqual(page.items.first?.reference, following.items.first?.reference); XCTAssertNil(following.next)
        XCTAssertThrowsError(try store.listCapturedImports(limit: 1,
            after: .init(library: .fresh(), invocation: .fresh(), request: .fresh()))) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
    }
    func testNonfiniteSingularOutOfBoundsAndFalseDensityAreRejected() throws {
        XCTAssertThrowsError(try CaptureRect(x: .infinity, y: 0, width: 1, height: 1))
        XCTAssertThrowsError(try CaptureAffineTransform(a: 1, b: 1, c: 1, d: 1, tx: 0, ty: 0))
        let piece = try CapturePiece(source: .init(kind: .display), coordinateSpace: .screenPointsBottomLeft,
            sourceRect: .init(x: -10, y: 0, width: 10, height: 10), sourceToOutput: .init(a: 1, b: 0, c: 0, d: -1, tx: 10, ty: 10),
            outputRect: .init(x: 0, y: 0, width: 10, height: 10), sourceScaleX: .nan, sourceScaleY: 1)
        XCTAssertThrowsError(try CaptureProvenance(mode: .region, capturedAt: DomainExamples.instant(10),
            pixelWidth: 10, pixelHeight: 10, pieces: [piece]))
        let valid = try CaptureExamples.provenance()
        XCTAssertThrowsError(try CaptureProvenance(mode: valid.mode, capturedAt: valid.capturedAt,
            pixelWidth: 1, pixelHeight: 1, pieces: valid.pieces))
        XCTAssertThrowsError(try CaptureProvenance(mode: valid.mode, capturedAt: valid.capturedAt,
            pixelWidth: valid.pixelWidth, pixelHeight: valid.pixelHeight, pieces: valid.pieces, outputPixelsPerPoint: 0))
    }
    func testFiniteCoefficientsMustNotOverflowWhenMappingActualSourceCorners() throws {
        let overflowing = try CapturePiece(source: .init(kind: .display), coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: .init(x: Double.greatestFiniteMagnitude / 2, y: 0, width: 1, height: 1),
            sourceToOutput: .init(a: 4, b: 0, c: 0, d: 0.25, tx: 0, ty: 0),
            outputRect: .init(x: 0, y: 0, width: 1, height: 1))
        XCTAssertThrowsError(try CaptureProvenance(mode: .region, capturedAt: DomainExamples.instant(10),
            pixelWidth: 1, pixelHeight: 1, pieces: [overflowing]))
        let clipped = try CapturePiece(source: .init(kind: .display), coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: .init(x: -10, y: -10, width: 30, height: 30), sourceToOutput: .init(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0),
            outputRect: .init(x: 0, y: 0, width: 10, height: 10))
        XCTAssertNoThrow(try CaptureProvenance(mode: .region, capturedAt: DomainExamples.instant(10),
            pixelWidth: 10, pixelHeight: 10, pieces: [clipped]))
    }
}

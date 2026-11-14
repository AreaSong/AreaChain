import CoreContracts
import Domain
import Foundation
import XCTest

final class ImageEditsTests: XCTestCase {
    func testCoordinatesFollowEachCurrentCanvasAndKeepTheFixedSource() throws {
        let source = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        let operations: [ImageEditOperation] = [.crop(try .init(x: 1, y: 0, width: 3, height: 2)), .rotateClockwise90,
            .redact(.init(rect: try .init(x: 0, y: 2, width: 2, height: 1), red: 0, green: 0, blue: 0))]
        let definition = try ImageEditDefinition(source: source, originalSize: .init(width: 4, height: 2), operations: operations)
        XCTAssertEqual(definition.source, source); XCTAssertEqual(definition.originalSize, try .init(width: 4, height: 2))
        XCTAssertEqual(definition.outputSize, try .init(width: 2, height: 3)); XCTAssertEqual(definition.operations, operations)
        XCTAssertThrowsError(try ImageEditDefinition(source: source, originalSize: .init(width: 4, height: 2),
            operations: [.rotateClockwise90, .crop(try .init(x: 1, y: 0, width: 3, height: 2))]))
    }
    func testFourRotationsPreserveSizeWithoutErasingTheDeclaredOrder() throws {
        let source = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        let definition = try ImageEditDefinition(source: source, originalSize: .init(width: 3, height: 2),
            operations: Array(repeating: .rotateClockwise90, count: 4))
        XCTAssertEqual(definition.outputSize, definition.originalSize); XCTAssertEqual(definition.operations.count, 4)
    }
    func testInvalidDimensionsOverflowAndOutOfCanvasOperationsAreRejected() throws {
        XCTAssertThrowsError(try ImagePixelSize(width: Int.max, height: 2))
        XCTAssertThrowsError(try ImagePixelRect(x: Int.max, y: 0, width: 1, height: 1))
        XCTAssertThrowsError(try ImagePixelPoint(x: .nan, y: 0))
        let source = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        XCTAssertThrowsError(try ImageEditDefinition(source: source, originalSize: .init(width: 3, height: 2),
            operations: [.redact(.init(rect: try .init(x: 0, y: 1, width: 1, height: 2), red: 0, green: 0, blue: 0))]))
    }
    func testTextKeepsLiteralUTF8AndAnnotationGeometryIsExplicit() throws {
        let rect = try ImagePixelRect(x: 0, y: 0, width: 100, height: 50), black = ImageRGBA8(red: 0, green: 0, blue: 0, alpha: 255)
        let a = try ImageTextOverlay(text: "é", rect: rect, fontPostScriptName: "Menlo-Regular", fontSize: 12, color: black)
        let b = try ImageTextOverlay(text: "e\u{301}", rect: rect, fontPostScriptName: "Menlo-Regular", fontSize: 12, color: black)
        XCTAssertNotEqual(a, b)
        XCTAssertThrowsError(try ImageTextOverlay(text: "x", rect: rect, fontPostScriptName: "", fontSize: 12, color: black))
        XCTAssertThrowsError(try ImageArrowOverlay(start: .init(x: 1, y: 1), end: .init(x: 1, y: 1),
            strokeWidth: 1, headLength: 2, headWidth: 2, color: black))
    }
    func testRoundedDoubleBoundaryCannotPermitAPointBeyondAnIntMaxCanvas() throws {
        let source = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        let black = ImageRGBA8(red: 0, green: 0, blue: 0, alpha: 255)
        let outside = try ImageArrowOverlay(start: .init(x: 0, y: 0.5), end: .init(x: Double(Int.max), y: 0.5),
            strokeWidth: 1, headLength: 1, headWidth: 1, color: black)
        XCTAssertThrowsError(try ImageEditDefinition(source: source, originalSize: .init(width: Int.max, height: 1), operations: [.arrow(outside)])) {
            XCTAssertEqual($0 as? ImageEditValidation, .outsideCanvas)
        }
        let inside = try ImageArrowOverlay(start: .init(x: 0, y: 0.5), end: .init(x: Double(Int.max).nextDown, y: 0.5),
            strokeWidth: 1, headLength: 1, headWidth: 1, color: black)
        XCTAssertNoThrow(try ImageEditDefinition(source: source, originalSize: .init(width: Int.max, height: 1), operations: [.arrow(inside)]))
    }

}

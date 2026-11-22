import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class DocumentTableCSVTests: XCTestCase {
    func testStrictTextExchangePreservesWhitespaceTrailingCellsBOMAndNewlines() throws {
        let first = "\u{FEFF}前缀 e\u{301}"
        let input = Data([0xEF, 0xBB, 0xBF]) + Data("\"\(first)\",\"a, \"\"b\"\"\r\nc\rd\ne\",\r\n=SUM(A1), +literal ,@name\n".utf8)
        let rows = try DocumentTableCSV.decode(input)
        let expected = [[first, "a, \"b\"\r\nc\rd\ne", ""], ["=SUM(A1)", " +literal ", "@name"]]
        XCTAssertEqual(bytes(rows), bytes(expected))
        let encoded = try DocumentTableCSV.encode(table(rows))
        XCTAssertEqual(bytes(try DocumentTableCSV.decode(encoded)), bytes(expected))
        XCTAssertEqual(try DocumentTableCSV.encode(table([[""]])), Data("\"\"\r\n".utf8))
        XCTAssertEqual(try DocumentTableCSV.decode(Data("\"\"\r\n".utf8)), [[""]])
        XCTAssertEqual(try DocumentTableCSV.decode(Data("x\n".utf8)), [["x"]])
        XCTAssertEqual(try DocumentTableCSV.decode(Data("x\n\n".utf8)), [["x"], [""]])
    }

    func testEmptyMalformedRaggedAndNonUTF8InputsRejectTheWholeTable() {
        for empty in [Data(), Data([0xEF, 0xBB, 0xBF])] { rejects(empty, .empty) }
        for malformed in ["\"open", "a\"b", "\"a\"x", "a\rb"] { rejects(Data(malformed.utf8), .malformed) }
        rejects(Data([0xFF, 0x2C, 0x61]), .malformed)
        rejects(Data("a,b\nc\n".utf8), .nonRectangular)
        rejects(Data("a,b\n\n".utf8), .nonRectangular)
    }

    func testByteAndShapeLimitsIncludeUTF8QuoteExpansionAndAllCells() throws {
        let max = DocumentTableCSV.maximumBytes
        let exactly = String(repeating: "é", count: max / 2)
        XCTAssertEqual(try DocumentTableCSV.decode(Data(exactly.utf8)).first?.first?.utf8.count, max)
        rejects(Data((exactly + "x").utf8), .byteLimit)
        let quotes = String(repeating: "\"", count: (max - 4) / 2)
        XCTAssertEqual(try DocumentTableCSV.encode(table([[quotes]])).count, max)
        XCTAssertThrowsError(try DocumentTableCSV.encode(table([[quotes + "\""]]))) {
            XCTAssertEqual($0 as? DocumentTableCSVError, .byteLimit)
        }
        let columns = DocumentTableCSV.maximumColumns
        let row = Array(repeating: "x", count: columns)
        let rowCount = DocumentTableCSV.maximumCells / columns
        let full = Array(repeating: row, count: rowCount)
        let over = full + [row]
        XCTAssertEqual(try DocumentTableCSV.decode(DocumentTableCSV.encode(table(full))).count, rowCount)
        XCTAssertThrowsError(try DocumentTableCSV.encode(table(over))) { XCTAssertEqual($0 as? DocumentTableCSVError, .shapeLimit) }
        rejects(Data(Array(repeating: row.joined(separator: ","), count: rowCount + 1).joined(separator: "\n").utf8), .shapeLimit)
        rejects(Data(String(repeating: "x\n", count: DocumentTableCSV.maximumRows + 1).utf8), .shapeLimit)
        rejects(Data((String(repeating: "x,", count: columns) + "x").utf8), .shapeLimit)
    }

    func testBoundedVersionChecksSizeBeforeAttemptingToReadBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let data = Data("x,例\n".utf8)
        let (request, snapshot) = try ResourceExamples.stage(store, index: 301, bytes: data)
        guard case .committed = try store.commitResource(request) else { return XCTFail("资源发布未完成") }
        let ref = snapshot.content.reference
        let read = try store.openResourceVersion(ref, maximumByteCount: data.count)
        XCTAssertEqual(try read.source.read(offset: 0, maximumByteCount: data.count), data)
        try FileManager.default.removeItem(at: ResourceExamples.blob(fixture, snapshot.content))
        XCTAssertThrowsError(try store.openResourceVersion(ref, maximumByteCount: data.count - 1)) {
            XCTAssertEqual($0 as? ResourceValidation, .byteBudget)
        }
        XCTAssertThrowsError(try store.openResourceVersion(ref, maximumByteCount: data.count)) {
            XCTAssertEqual($0 as? ResourceValidation, .missingBytes)
        }
    }

    private func rejects(_ data: Data, _ error: DocumentTableCSVError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try DocumentTableCSV.decode(data), file: file, line: line) {
            XCTAssertEqual($0 as? DocumentTableCSVError, error, file: file, line: line)
        }
    }

    private func bytes(_ strings: [[String]]) -> [[[UInt8]]] { strings.map { $0.map { Array($0.utf8) } } }

    private func table(_ rows: [[String]]) throws -> DocumentTable {
        let columns = (rows.first ?? []).map { _ in TableColumnID.fresh() }
        return try .init(columns: columns, rows: rows.map { row in
            .init(id: .fresh(), cells: zip(columns, row).map { .init(column: $0, text: $1) })
        })
    }
}

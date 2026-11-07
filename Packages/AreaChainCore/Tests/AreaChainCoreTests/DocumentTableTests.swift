import CoreContracts
import Domain
import XCTest

final class DocumentTableTests: XCTestCase {
    private func document(_ table: DocumentTable) throws -> ContentDocument {
        try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision,
            blocks: [ContentBlock(id: DocumentExamples.block(0), content: .table(table)), DocumentExamples.paragraph(1, "组外")])
    }
    private func cell(_ row: Int, _ column: Int) -> BodyLocation {
        .init(owner: DocumentExamples.record.object,
              position: .tableCell(block: DocumentExamples.block(0), row: DocumentExamples.row(row), column: DocumentExamples.column(column)))
    }

    func testShapeRejectsEmptyDuplicateAndIncompleteCellCoordinates() throws {
        let table = try DocumentExamples.table()
        XCTAssertThrowsError(try DocumentTable(columns: [], rows: table.rows)) { XCTAssertEqual($0 as? DocumentValidation, .emptyTable) }
        XCTAssertThrowsError(try DocumentTable(columns: table.columns, rows: [])) { XCTAssertEqual($0 as? DocumentValidation, .emptyTable) }
        XCTAssertThrowsError(try DocumentTable(columns: [table.columns[0], table.columns[0]], rows: table.rows)) {
            XCTAssertEqual($0 as? DocumentValidation, .duplicateTableColumnID)
        }
        XCTAssertThrowsError(try DocumentTable(columns: table.columns, rows: [table.rows[0], table.rows[0]])) {
            XCTAssertEqual($0 as? DocumentValidation, .duplicateTableRowID)
        }
        for cells in [[table.rows[0].cells[0]], [table.rows[0].cells[0], table.rows[0].cells[0]], table.rows[0].cells.reversed().map { $0 }] {
            XCTAssertThrowsError(try DocumentTable(columns: table.columns, rows: [.init(id: DocumentExamples.row(0), cells: cells)])) {
                XCTAssertEqual($0 as? DocumentValidation, .invalidTable)
            }
        }
    }

    func testInsertRowAndColumnKeepExistingIDsAndLiteralFormulaLikeText() throws {
        let original = try document(DocumentExamples.table())
        let row = DocumentTableRow(id: DocumentExamples.row(2), cells: [
            .init(column: DocumentExamples.column(0), text: "新行"), .init(column: DocumentExamples.column(1), text: "🙂\n第二行")])
        let edits: [DocumentEdit] = [.table(DocumentExamples.block(0), .insertRow(row, before: DocumentExamples.row(0))),
            .table(DocumentExamples.block(0), .insertColumn(DocumentExamples.column(2),
                values: [DocumentExamples.row(0): "=SUM(A1:A2)", DocumentExamples.row(1): "", DocumentExamples.row(2): "/task complete |"],
                before: DocumentExamples.column(1)))]
        let changed = try original.applying(edits, context: DocumentExamples.context()).document
        guard case .table(let table) = changed.blocks[0].content else { return XCTFail("应保持表格") }
        XCTAssertEqual(table.rows.map(\.id), [DocumentExamples.row(2), DocumentExamples.row(0), DocumentExamples.row(1)])
        XCTAssertEqual(table.columns, [DocumentExamples.column(0), DocumentExamples.column(2), DocumentExamples.column(1)])
        XCTAssertEqual(try changed.text(at: cell(0, 2)), "=SUM(A1:A2)")
        XCTAssertEqual(try changed.text(at: cell(0, 1)), "乙")
        XCTAssertEqual(try changed.text(at: cell(2, 1)), "🙂\n第二行")
        XCTAssertEqual(changed.blocks[1], original.blocks[1])
        XCTAssertEqual(try original.text(at: cell(0, 0)), "甲")
    }

    func testColumnDeletionDoesNotRetargetOldCellToAdjacentColumn() throws {
        let original = try document(DocumentExamples.table())
        let changed = try original.applying([.table(DocumentExamples.block(0), .removeColumn(DocumentExamples.column(0)))],
                                            context: DocumentExamples.context()).document
        XCTAssertFalse(changed.contains(cell(1, 0)))
        XCTAssertThrowsError(try changed.text(at: cell(1, 0))) { XCTAssertEqual($0 as? DocumentValidation, .missingColumn) }
        XCTAssertEqual(try changed.text(at: cell(1, 1)), "丁")
        XCTAssertEqual(try original.text(at: cell(1, 0)), "丙")
    }

    func testRowAndColumnMovesPreserveCellBinding() throws {
        let original = try document(DocumentExamples.table())
        let changed = try original.applying([
            .table(DocumentExamples.block(0), .moveRow(DocumentExamples.row(1), before: DocumentExamples.row(0))),
            .table(DocumentExamples.block(0), .moveColumn(DocumentExamples.column(1), before: DocumentExamples.column(0)))
        ], context: DocumentExamples.context()).document
        guard case .table(let table) = changed.blocks[0].content else { return XCTFail("应保持表格") }
        XCTAssertEqual(table.rows.map(\.id), [DocumentExamples.row(1), DocumentExamples.row(0)])
        XCTAssertEqual(table.columns, [DocumentExamples.column(1), DocumentExamples.column(0)])
        XCTAssertEqual(try changed.text(at: cell(1, 0)), "丙")
        XCTAssertEqual(try changed.text(at: cell(0, 1)), "乙")
    }

    func testDeletingLastRowOrColumnRejectsButWholeTableBlockCanBeRemoved() throws {
        let table = try DocumentTable(columns: [DocumentExamples.column(0)], rows: [
            .init(id: DocumentExamples.row(0), cells: [.init(column: DocumentExamples.column(0), text: "唯一")])])
        let original = try document(table)
        for edit in [DocumentTableEdit.removeRow(DocumentExamples.row(0)), .removeColumn(DocumentExamples.column(0))] {
            XCTAssertThrowsError(try original.applying([.table(DocumentExamples.block(0), edit)], context: DocumentExamples.context())) {
                XCTAssertEqual($0 as? DocumentValidation, .emptyTable)
            }
        }
        let changed = try original.applying([.remove(DocumentExamples.block(0))], context: DocumentExamples.context()).document
        XCTAssertEqual(changed.blocks, [original.blocks[1]])
        XCTAssertEqual(try original.text(at: cell(0, 0)), "唯一")
    }

    func testLateInvalidTableEditAndCoverageMismatchKeepOriginal() throws {
        let original = try document(DocumentExamples.table())
        XCTAssertThrowsError(try original.applying([
            .table(DocumentExamples.block(0), .setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: "候选")),
            .table(DocumentExamples.block(0), .removeRow(DocumentExamples.row(99)))
        ], context: DocumentExamples.context())) { XCTAssertEqual($0 as? DocumentValidation, .missingRow) }
        for values in [[DocumentExamples.row(0): "缺失"], [DocumentExamples.row(0): "甲", DocumentExamples.row(1): "乙", DocumentExamples.row(99): "多余"]] {
            XCTAssertThrowsError(try original.applying([.table(DocumentExamples.block(0),
                .insertColumn(DocumentExamples.column(2), values: values, before: nil))], context: DocumentExamples.context())) {
                XCTAssertEqual($0 as? DocumentValidation, .invalidTable)
            }
        }
        XCTAssertEqual(try original.text(at: cell(0, 0)), "甲")
    }

    func testBatchCannotDeleteAndReinsertOldRowOrColumnIdentity() throws {
        let table = try DocumentExamples.table()
        let original = try document(table)
        XCTAssertThrowsError(try original.applying([
            .table(DocumentExamples.block(0), .removeRow(DocumentExamples.row(0))),
            .table(DocumentExamples.block(0), .insertRow(table.rows[0], before: nil))
        ], context: DocumentExamples.context())) { XCTAssertEqual($0 as? DocumentValidation, .duplicateTableRowID) }
        XCTAssertThrowsError(try original.applying([
            .table(DocumentExamples.block(0), .removeColumn(DocumentExamples.column(0))),
            .table(DocumentExamples.block(0), .insertColumn(DocumentExamples.column(0),
                values: [DocumentExamples.row(0): "新甲", DocumentExamples.row(1): "新丙"], before: nil))
        ], context: DocumentExamples.context())) { XCTAssertEqual($0 as? DocumentValidation, .duplicateTableColumnID) }
        XCTAssertEqual(try original.text(at: cell(0, 0)), "甲")
    }

    func testStaleOrDeletedTargetNeverFallsThroughToRemainingRow() throws {
        let original = try document(DocumentExamples.table())
        let changed = try original.applying([.table(DocumentExamples.block(0), .removeRow(DocumentExamples.row(0)))],
                                            context: DocumentExamples.context()).document
        let edit = DocumentEdit.table(DocumentExamples.block(0), .setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: "离线候选"))
        XCTAssertThrowsError(try changed.applying([edit], context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? DomainValidation, .staleRevision)
        }
        XCTAssertThrowsError(try changed.applying([edit], context: DocumentExamples.context(expected: changed.revision))) {
            XCTAssertEqual($0 as? DocumentValidation, .missingRow)
        }
        XCTAssertEqual(try changed.text(at: cell(1, 0)), "丙")
    }

    func testCellLiteralUnicodeDifferenceChangesRevisionAndExactRepeatDoesNot() throws {
        let table = try DocumentTable(columns: [DocumentExamples.column(0)], rows: [
            .init(id: DocumentExamples.row(0), cells: [.init(column: DocumentExamples.column(0), text: "\u{E9}")])])
        let original = try document(table)
        let edit = DocumentEdit.table(DocumentExamples.block(0), .setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: "e\u{301}"))
        guard case .changed(let result) = try original.applying([edit], context: DocumentExamples.context()) else {
            return XCTFail("不同字面标量必须保存为变化")
        }
        XCTAssertEqual(try result.document.text(at: cell(0, 0)).unicodeScalars.map(\.value), [0x65, 0x301])
        XCTAssertEqual(try result.document.applying([edit], context: DocumentExamples.context(expected: result.document.revision)), .noChange(result.document))
    }
}

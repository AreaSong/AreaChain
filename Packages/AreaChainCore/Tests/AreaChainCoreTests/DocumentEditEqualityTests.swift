import CoreContracts
import Domain
import XCTest

final class DocumentEditEqualityTests: XCTestCase {
    private let composed = "\u{E9}\n"
    private let decomposed = "e\u{301}\n"

    private func contents(_ text: String) -> [ContentBlock.Content] {
        [.paragraph(text), .heading(level: 2, text: text), .quote(text), .listItem(marker: .bullet, text: text),
         .listItem(marker: .numbered(3), text: text), .listItem(marker: .checklist(true), text: text), .code(language: "swift", text: text)]
    }

    private func document(_ block: ContentBlock) throws -> ContentDocument {
        try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [block])
    }

    private func tableDocument() throws -> ContentDocument {
        try document(ContentBlock(id: DocumentExamples.block(0), content: .table(DocumentExamples.table())))
    }

    private func apply(_ edit: DocumentEdit, to document: ContentDocument) throws -> ContentDocument {
        try document.applying([edit], context: DocumentExamples.context()).document
    }

    func testReplaceTextEqualityMatchesAppliedLiteralBytesForAllKinds() throws {
        for content in contents("原文") {
            let block = try ContentBlock(id: DocumentExamples.block(0), content: content)
            let source = try document(block)
            let left = DocumentEdit.replaceText(block.id, composed)
            let right = DocumentEdit.replaceText(block.id, decomposed)
            let same = DocumentEdit.replaceText(block.id, "\u{E9}\n")
            XCTAssertNotEqual(left, right)
            XCTAssertEqual(left, same)
            let leftDocument = try apply(left, to: source)
            let rightDocument = try apply(right, to: source)
            XCTAssertNotEqual(leftDocument, rightDocument)
            XCTAssertEqual(leftDocument, try apply(same, to: source))
            let location = BodyLocation(owner: source.owner.object, position: .block(block.id))
            XCTAssertEqual(try leftDocument.text(at: location).unicodeScalars.map(\.value), [0xE9, 0x0A])
            XCTAssertEqual(try rightDocument.text(at: location).unicodeScalars.map(\.value), [0x65, 0x301, 0x0A])
            XCTAssertEqual(try source.text(at: location), "原文")
        }
    }

    func testInsertedBlockAndRowPayloadEqualityUsesSameLiteralContract() throws {
        let empty = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [])
        for (left, right) in zip(contents(composed), contents(decomposed)) {
            let first = try DocumentEdit.insert(ContentBlock(id: DocumentExamples.block(0), content: left), before: nil)
            let second = try DocumentEdit.insert(ContentBlock(id: DocumentExamples.block(0), content: right), before: nil)
            XCTAssertNotEqual(first, second)
            XCTAssertNotEqual(try apply(first, to: empty), try apply(second, to: empty))
            XCTAssertEqual(first, first)
        }
        let source = try tableDocument()
        let firstRow = DocumentTableRow(id: DocumentExamples.row(2), cells: [
            .init(column: DocumentExamples.column(0), text: composed), .init(column: DocumentExamples.column(1), text: "保持")])
        let secondRow = DocumentTableRow(id: firstRow.id, cells: [
            .init(column: DocumentExamples.column(0), text: decomposed), .init(column: DocumentExamples.column(1), text: "保持")])
        let first = DocumentTableEdit.insertRow(firstRow, before: nil), second = DocumentTableEdit.insertRow(secondRow, before: nil)
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(try apply(.table(DocumentExamples.block(0), first), to: source),
                          try apply(.table(DocumentExamples.block(0), second), to: source))
    }

    func testSetCellAndOuterTableEditEqualityAgreeWithDifferentResults() throws {
        let source = try tableDocument()
        let first = DocumentTableEdit.setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: composed)
        let second = DocumentTableEdit.setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: decomposed)
        let same = DocumentTableEdit.setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: "\u{E9}\n")
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, same)
        let left = DocumentEdit.table(DocumentExamples.block(0), first), right = DocumentEdit.table(DocumentExamples.block(0), second)
        XCTAssertNotEqual(left, right)
        XCTAssertEqual(left, .table(DocumentExamples.block(0), same))
        let location = BodyLocation(owner: source.owner.object, position: .tableCell(block: DocumentExamples.block(0),
            row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
        XCTAssertEqual(try apply(left, to: source).text(at: location).unicodeScalars.map(\.value), [0xE9, 0x0A])
        XCTAssertEqual(try apply(right, to: source).text(at: location).unicodeScalars.map(\.value), [0x65, 0x301, 0x0A])
        XCTAssertNotEqual(try apply(left, to: source), try apply(right, to: source))
        XCTAssertEqual(try source.text(at: location), "甲")
    }

    func testColumnDictionaryEqualityUsesExactValuesAndKeysButNotInsertionOrder() throws {
        let source = try tableDocument()
        let values = [DocumentExamples.row(0): composed, DocumentExamples.row(1): "保持"]
        var reversed: [TableRowID: String] = [:]
        reversed[DocumentExamples.row(1)] = "保持"; reversed[DocumentExamples.row(0)] = "\u{E9}\n"
        let different = [DocumentExamples.row(0): decomposed, DocumentExamples.row(1): "保持"]
        let wrongKeys = [DocumentExamples.row(0): composed, DocumentExamples.row(99): "保持"]
        let swapped = [DocumentExamples.row(0): "保持", DocumentExamples.row(1): composed]
        let first = DocumentTableEdit.insertColumn(DocumentExamples.column(2), values: values, before: nil)
        let same = DocumentTableEdit.insertColumn(DocumentExamples.column(2), values: reversed, before: nil)
        let changed = DocumentTableEdit.insertColumn(DocumentExamples.column(2), values: different, before: nil)
        XCTAssertEqual(first, same)
        XCTAssertNotEqual(first, changed)
        XCTAssertNotEqual(first, .insertColumn(DocumentExamples.column(2), values: wrongKeys, before: nil))
        XCTAssertNotEqual(first, .insertColumn(DocumentExamples.column(2), values: swapped, before: nil))
        XCTAssertEqual(try apply(.table(DocumentExamples.block(0), first), to: source),
                       try apply(.table(DocumentExamples.block(0), same), to: source))
        XCTAssertNotEqual(try apply(.table(DocumentExamples.block(0), first), to: source),
                          try apply(.table(DocumentExamples.block(0), changed), to: source))
        XCTAssertThrowsError(try apply(.table(DocumentExamples.block(0),
            .insertColumn(DocumentExamples.column(2), values: wrongKeys, before: nil)), to: source)) {
            XCTAssertEqual($0 as? DocumentValidation, .invalidTable)
        }
    }

    func testAllEditCasesRemainReflexiveAndDistinguishTargetsAnchorsAndFlags() throws {
        let row = try DocumentExamples.table().rows[0]
        let tableEdits: [DocumentTableEdit] = [
            .setCell(row: row.id, column: DocumentExamples.column(0), text: "x"), .insertRow(row, before: nil),
            .removeRow(row.id), .moveRow(row.id, before: nil), .insertColumn(DocumentExamples.column(2), values: [:], before: nil),
            .removeColumn(DocumentExamples.column(0)), .moveColumn(DocumentExamples.column(0), before: nil)]
        for edit in tableEdits { XCTAssertEqual(edit, edit) }
        let edits: [DocumentEdit] = [try .insert(DocumentExamples.paragraph(2, "x"), before: nil), .remove(DocumentExamples.block(0)),
            .move(DocumentExamples.block(0), before: nil), .replaceText(DocumentExamples.block(0), "x"),
            .setChecklist(DocumentExamples.block(0), checked: true), .table(DocumentExamples.block(0), tableEdits[0])]
        for edit in edits { XCTAssertEqual(edit, edit) }
        XCTAssertNotEqual(DocumentEdit.remove(DocumentExamples.block(0)), .remove(DocumentExamples.block(1)))
        XCTAssertNotEqual(DocumentEdit.move(DocumentExamples.block(0), before: nil), .move(DocumentExamples.block(0), before: DocumentExamples.block(1)))
        XCTAssertNotEqual(DocumentEdit.setChecklist(DocumentExamples.block(0), checked: true), .setChecklist(DocumentExamples.block(0), checked: false))
        XCTAssertNotEqual(DocumentTableEdit.removeRow(row.id), .removeRow(DocumentExamples.row(99)))
        XCTAssertNotEqual(DocumentTableEdit.moveColumn(DocumentExamples.column(0), before: nil),
                          .moveColumn(DocumentExamples.column(0), before: DocumentExamples.column(1)))
        XCTAssertNotEqual(DocumentEdit.table(DocumentExamples.block(0), tableEdits[0]), .table(DocumentExamples.block(1), tableEdits[0]))
    }

    func testCodeLanguageEqualityIsLiteralAndPropagatesThroughInsertEdit() throws {
        let source = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [])
        let first = try ContentBlock(id: DocumentExamples.block(0), content: .code(language: composed, text: "正文"))
        let second = try ContentBlock(id: DocumentExamples.block(0), content: .code(language: decomposed, text: "正文"))
        let left = DocumentEdit.insert(first, before: nil), right = DocumentEdit.insert(second, before: nil)
        XCTAssertNotEqual(left, right)
        XCTAssertNotEqual(try apply(left, to: source), try apply(right, to: source))
        let none = try ContentBlock(id: DocumentExamples.block(0), content: .code(language: nil, text: "正文"))
        let empty = try ContentBlock(id: DocumentExamples.block(0), content: .code(language: "", text: "正文"))
        XCTAssertNotEqual(DocumentEdit.insert(none, before: nil), .insert(empty, before: nil))
    }

    func testEqualLengthDifferentLiteralBytesAndNewlineFormsAreNotEqual() throws {
        for (left, right) in [("ab", "ac"), ("\n", "\r"), ("\r\n", "\n")] {
            XCTAssertNotEqual(DocumentEdit.replaceText(DocumentExamples.block(0), left), .replaceText(DocumentExamples.block(0), right))
            XCTAssertNotEqual(DocumentTableEdit.setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: left),
                .setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: right))
            XCTAssertNotEqual(DocumentTableEdit.insertColumn(DocumentExamples.column(2), values: [DocumentExamples.row(0): left], before: nil),
                .insertColumn(DocumentExamples.column(2), values: [DocumentExamples.row(0): right], before: nil))
        }
    }
}

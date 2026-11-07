import CoreContracts
import Domain
import XCTest

final class ContentDocumentTests: XCTestCase {
    func testAllTextBlockKindsKeepUnicodeScalarsAndLiteralNewlines() throws {
        let text = "中文🙂\ne\u{301}\r\n/task complete | > //"
        let contents: [ContentBlock.Content] = [.paragraph(text), .heading(level: 3, text: text), .quote(text),
            .listItem(marker: .bullet, text: text), .listItem(marker: .numbered(2), text: text),
            .listItem(marker: .checklist(false), text: text), .code(language: "swift", text: text)]
        let blocks = try contents.enumerated().map { try ContentBlock(id: DocumentExamples.block($0.offset), content: $0.element) }
        let document = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
        for block in blocks {
            let actual = try document.text(at: .init(owner: document.owner.object, position: .block(block.id)))
            XCTAssertEqual(Array(actual.utf8), Array(text.utf8))
        }
        for level in [0, 7] {
            XCTAssertThrowsError(try ContentBlock(id: DocumentExamples.block(99), content: .heading(level: level, text: "x"))) {
                XCTAssertEqual($0 as? DocumentValidation, .invalidHeading)
            }
        }
        XCTAssertThrowsError(try ContentBlock(id: DocumentExamples.block(99), content: .listItem(marker: .numbered(0), text: "x"))) {
            XCTAssertEqual($0 as? DocumentValidation, .invalidListNumber)
        }
    }

    func testRepeatedBlockAndRelationIdentitiesAreRejected() throws {
        let paragraph = try DocumentExamples.paragraph(0, "x")
        XCTAssertThrowsError(try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [paragraph, paragraph])) {
            XCTAssertEqual($0 as? DocumentValidation, .duplicateBlockID)
        }
        let references = try [DocumentExamples.reference(0, occurrence: 0), DocumentExamples.reference(1, occurrence: 0)]
        XCTAssertThrowsError(try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: references)) {
            XCTAssertEqual($0 as? DocumentValidation, .duplicateRelationID)
        }
    }

    func testSameResourceHasIndependentOccurrencesAndCurrentFixedVersions() throws {
        let fixed = ContentReference.fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision))
        let blocks = try [DocumentExamples.reference(0, occurrence: 0), DocumentExamples.reference(1, occurrence: 1, target: fixed)]
        let document = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
        XCTAssertEqual(document.relations.map(\.id), [DocumentExamples.relation(0), DocumentExamples.relation(1)])
        XCTAssertEqual(document.relations.map(\.target), [.current(ContractExamples.resource), fixed])
        XCTAssertEqual(document.relations.map(\.source.position), [.block(DocumentExamples.block(0)), .block(DocumentExamples.block(1))])
        XCTAssertEqual(document.relations.map { $0.target.object }, [ContractExamples.resource, ContractExamples.resource])
    }

    func testReferenceSourceAndLibraryMustMatchDocumentPosition() throws {
        let wrong = try DocumentExamples.reference(0, occurrence: 0, owner: ContractExamples.task)
        XCTAssertThrowsError(try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [wrong])) {
            XCTAssertEqual($0 as? DocumentValidation, .referencePositionMismatch)
        }
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: ContractExamples.resource.object)
        let cross = try DocumentExamples.reference(0, occurrence: 0, target: .current(foreign), owner: foreign)
        XCTAssertThrowsError(try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [cross])) {
            XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary))
        }
        let location = BodyLocation(owner: DocumentExamples.record.object,
            position: .tableCell(block: DocumentExamples.block(0), row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
        let relation = try RelationRef(id: DocumentExamples.relation(0), source: location, target: .current(ContractExamples.resource))
        let block = try ContentBlock(id: DocumentExamples.block(0), content: .reference(kind: .resource, relation: relation))
        XCTAssertThrowsError(try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [block])) {
            XCTAssertEqual($0 as? DocumentValidation, .referencePositionMismatch)
        }
    }

    func testTwoTablesMayShareLocalIDsWithoutSharingCellLocations() throws {
        let first = try DocumentExamples.table()
        let second = try DocumentTable(columns: first.columns, rows: first.rows.map { row in
            .init(id: row.id, cells: row.cells.map { .init(column: $0.column, text: "第二表") })
        })
        let blocks = try [ContentBlock(id: DocumentExamples.block(0), content: .table(first)),
                          ContentBlock(id: DocumentExamples.block(1), content: .table(second))]
        let document = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
        let one = BodyLocation(owner: document.owner.object,
            position: .tableCell(block: blocks[0].id, row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
        let two = BodyLocation(owner: document.owner.object,
            position: .tableCell(block: blocks[1].id, row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
        XCTAssertEqual(try document.text(at: one), "甲")
        XCTAssertEqual(try document.text(at: two), "第二表")
        XCTAssertNotEqual(one, two)
    }

    func testBoundedWideDocumentDoesNotDropBlocksOrLiteralContent() throws {
        let blocks = try (0..<1_000).map { try DocumentExamples.paragraph($0, "中文\n/task complete | > //") }
        let document = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
        let result = try document.applying([.move(DocumentExamples.block(999), before: DocumentExamples.block(0))],
                                          context: DocumentExamples.context()).document
        XCTAssertEqual(result.blocks.count, 1_000)
        XCTAssertEqual(result.blocks.first?.id, DocumentExamples.block(999))
        XCTAssertEqual(Set(result.blocks.map(\.id)), Set(blocks.map(\.id)))
        XCTAssertEqual(document.blocks.first?.id, DocumentExamples.block(0))
    }

    func testRecordAndTaskDescriptionUseSameLiteralBodyModel() throws {
        let literal = "中文🙂\n/task complete @selected | > // =SUM(A1:A2)"
        let blocks = [try DocumentExamples.paragraph(0, literal)]
        for owner in [DocumentExamples.record, DocumentExamples.task] {
            let document = try ContentDocument(owner: owner, revision: ContractExamples.revision, blocks: blocks)
            XCTAssertEqual(try document.text(at: .init(owner: owner.object, position: .block(DocumentExamples.block(0)))), literal)
            let edited = try document.applying([.replaceText(DocumentExamples.block(0), " 新正文\n第二行 ")],
                                               context: DocumentExamples.context(owner: owner)).document
            XCTAssertEqual(edited.blocks[0].id, blocks[0].id)
            XCTAssertEqual(try edited.text(at: .init(owner: owner.object, position: .block(DocumentExamples.block(0)))), " 新正文\n第二行 ")
            XCTAssertEqual(document.blocks, blocks)
        }
    }

    func testDeleteRowKeepsRemainingStableCellAndOldLocationMissing() throws {
        let table = try DocumentExamples.table()
        let block = try ContentBlock(id: DocumentExamples.block(0), content: .table(table))
        let document = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [block])
        let edited = try document.applying([.table(block.id, .removeRow(DocumentExamples.row(0)))], context: DocumentExamples.context()).document
        let removed = BodyLocation(owner: document.owner.object,
            position: .tableCell(block: block.id, row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
        let retained = BodyLocation(owner: document.owner.object,
            position: .tableCell(block: block.id, row: DocumentExamples.row(1), column: DocumentExamples.column(0)))
        XCTAssertFalse(edited.contains(removed))
        XCTAssertEqual(try edited.text(at: retained), "丙")
        XCTAssertThrowsError(try edited.text(at: removed)) { XCTAssertEqual($0 as? DocumentValidation, .missingRow) }
        XCTAssertEqual(try document.text(at: removed), "甲")
    }

    func testLateInvalidEditDoesNotReturnPartialValueAndNoChangeKeepsRevision() throws {
        let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision,
                                           blocks: [DocumentExamples.paragraph(0, "原文")])
        XCTAssertThrowsError(try original.applying([.replaceText(DocumentExamples.block(0), "候选"), .remove(DocumentExamples.block(99))],
                                                  context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? DocumentValidation, .missingBlock)
        }
        XCTAssertEqual(try original.text(at: .init(owner: original.owner.object, position: .block(DocumentExamples.block(0)))), "原文")
        XCTAssertEqual(try original.applying([.replaceText(DocumentExamples.block(0), "原文")],
            context: DocumentExamples.context(new: ContractExamples.revision)), .noChange(original))
    }
}

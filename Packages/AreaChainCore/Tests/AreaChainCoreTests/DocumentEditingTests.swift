import CoreContracts
import Domain
import XCTest

final class DocumentEditingTests: XCTestCase {
    func testMovePreservesIdentityReferenceSourceAndUnrelatedBlocks() throws {
        let blocks = try [DocumentExamples.paragraph(0, "首"), DocumentExamples.reference(1, occurrence: 1), DocumentExamples.paragraph(2, "末")]
        let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
        let result = try original.applying([.move(DocumentExamples.block(1), before: DocumentExamples.block(0))], context: DocumentExamples.context())
        guard case .changed(let change) = result else { return XCTFail("应有顺序变化") }
        XCTAssertEqual(change.document.blocks.map(\.id), [DocumentExamples.block(1), DocumentExamples.block(0), DocumentExamples.block(2)])
        XCTAssertEqual(change.document.blocks[0], blocks[1])
        XCTAssertEqual(change.document.blocks[2], blocks[2])
        XCTAssertEqual(change.document.relations, original.relations)
        XCTAssertEqual(change.relations.inserted, [])
        XCTAssertEqual(change.relations.removed, [])
    }

    func testDeletingReferenceOnlyReportsThatAppearanceAndKeepsOtherReference() throws {
        let blocks = try [DocumentExamples.reference(0, occurrence: 0), DocumentExamples.reference(1, occurrence: 1)]
        let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
        guard case .changed(let result) = try original.applying([.remove(DocumentExamples.block(0))], context: DocumentExamples.context()) else {
            return XCTFail("应移除出现关系")
        }
        XCTAssertEqual(result.relations.removed, [original.relations[0]])
        XCTAssertEqual(result.relations.inserted, [])
        XCTAssertEqual(result.document.relations, [original.relations[1]])
        XCTAssertEqual(result.document.relations[0].target.object, ContractExamples.resource)
    }

    func testStaleOwnerAndUnchangedRevisionRejectWithoutChangingInput() throws {
        let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision,
                                           blocks: [DocumentExamples.paragraph(0, "原文")])
        let edits = [DocumentEdit.replaceText(DocumentExamples.block(0), "候选")]
        XCTAssertThrowsError(try original.applying(edits, context: DocumentExamples.context(expected: ContractExamples.nextRevision))) {
            XCTAssertEqual($0 as? DomainValidation, .staleRevision)
        }
        XCTAssertThrowsError(try original.applying(edits, context: DocumentExamples.context(owner: DocumentExamples.task))) {
            XCTAssertEqual($0 as? DocumentValidation, .ownerMismatch)
        }
        XCTAssertThrowsError(try original.applying(edits, context: DocumentExamples.context(new: original.revision))) {
            XCTAssertEqual($0 as? DomainValidation, .unchangedRevision)
        }
        XCTAssertEqual(try original.text(at: .init(owner: original.owner.object, position: .block(DocumentExamples.block(0)))), "原文")
    }

    func testDeleteThenReinsertOldBlockOrRelationIDCannotRebindLocation() throws {
        let reference = try DocumentExamples.reference(0, occurrence: 0)
        let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [reference])
        XCTAssertThrowsError(try original.applying([.remove(reference.id), .insert(DocumentExamples.paragraph(0, "替换"), before: nil)],
                                                  context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? DocumentValidation, .duplicateBlockID)
        }
        let reusedRelation = try DocumentExamples.reference(1, occurrence: 0)
        XCTAssertThrowsError(try original.applying([.remove(reference.id), .insert(reusedRelation, before: nil)], context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? DocumentValidation, .duplicateRelationID)
        }
        XCTAssertEqual(original.blocks, [reference])
    }

    func testLiteralUnicodeNormalizationDifferenceIsARealEditForEveryTextKind() throws {
        let composed = "\u{00E9}\n", decomposed = "e\u{0301}\n"
        let contents: [ContentBlock.Content] = [.paragraph(composed), .heading(level: 1, text: composed), .quote(composed),
            .listItem(marker: .bullet, text: composed), .code(language: "swift", text: composed)]
        for (index, content) in contents.enumerated() {
            let block = try ContentBlock(id: DocumentExamples.block(index), content: content)
            let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [block])
            guard case .changed(let result) = try original.applying([.replaceText(block.id, decomposed)], context: DocumentExamples.context()) else {
                return XCTFail("不同原文字节不能误判无变化")
            }
            let text = try result.document.text(at: .init(owner: original.owner.object, position: .block(block.id)))
            XCTAssertEqual(text.unicodeScalars.map(\.value), [0x65, 0x301, 0x0A])
            XCTAssertEqual(try original.text(at: .init(owner: original.owner.object, position: .block(block.id))).unicodeScalars.map(\.value), [0xE9, 0x0A])
        }
    }

    func testInsertChecklistAndNoOpMovesKeepExpectedLiteralValues() throws {
        let one = try DocumentExamples.paragraph(0, "首")
        let check = try ContentBlock(id: DocumentExamples.block(1), content: .listItem(marker: .checklist(false), text: "仍是清单"))
        let original = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [one])
        let edited = try original.applying([.insert(check, before: nil), .setChecklist(check.id, checked: true)],
                                          context: DocumentExamples.context()).document
        XCTAssertEqual(edited.blocks[1].content, .listItem(marker: .checklist(true), text: "仍是清单"))
        XCTAssertEqual(edited.blocks[0], one)
        XCTAssertEqual(try edited.applying([.move(check.id, before: nil)], context: DocumentExamples.context(expected: edited.revision)), .noChange(edited))
        XCTAssertEqual(try edited.applying([], context: DocumentExamples.context(expected: edited.revision)), .noChange(edited))
    }
}

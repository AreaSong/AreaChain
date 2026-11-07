import CoreContracts
import Domain
import XCTest

final class DocumentCopyTests: XCTestCase {
    private func original() throws -> ContentDocument {
        let table = try DocumentExamples.table()
        let fixed = ContentReference.fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision))
        let blocks = try [ContentBlock(id: DocumentExamples.block(0), content: .table(table)),
            ContentBlock(id: DocumentExamples.block(1), content: .table(table)),
            DocumentExamples.reference(2, occurrence: 0, target: fixed), DocumentExamples.paragraph(3, "原文\n🙂")]
        return try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: blocks)
    }

    private func ids() -> DocumentCopyIDs {
        .init(blocks: [DocumentExamples.block(0): DocumentExamples.block(10), DocumentExamples.block(1): DocumentExamples.block(11),
                       DocumentExamples.block(2): DocumentExamples.block(12), DocumentExamples.block(3): DocumentExamples.block(13)],
              tables: [DocumentExamples.block(0): .init(rows: [DocumentExamples.row(0): DocumentExamples.row(10),
                                                              DocumentExamples.row(1): DocumentExamples.row(11)],
                  columns: [DocumentExamples.column(0): DocumentExamples.column(10), DocumentExamples.column(1): DocumentExamples.column(11)]),
                       DocumentExamples.block(1): .init(rows: [DocumentExamples.row(0): DocumentExamples.row(20),
                                                              DocumentExamples.row(1): DocumentExamples.row(21)],
                  columns: [DocumentExamples.column(0): DocumentExamples.column(20), DocumentExamples.column(1): DocumentExamples.column(21)])],
              relations: [DocumentExamples.relation(0): DocumentExamples.relation(10)])
    }

    func testCopyMapsFullPositionsAndPreservesTargetResourceAndFixedVersion() throws {
        let original = try original()
        let result = try original.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision, identities: ids())
        XCTAssertEqual(result.document.owner, DocumentExamples.task)
        XCTAssertEqual(result.document.blocks.map(\.id), [10, 11, 12, 13].map(DocumentExamples.block))
        XCTAssertEqual(result.locations.count, 13)
        let old = BodyLocation(owner: original.owner.object,
            position: .tableCell(block: DocumentExamples.block(1), row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
        let expected = BodyLocation(owner: DocumentExamples.task.object,
            position: .tableCell(block: DocumentExamples.block(11), row: DocumentExamples.row(20), column: DocumentExamples.column(20)))
        XCTAssertEqual(result.locations[old], expected)
        XCTAssertEqual(try result.document.text(at: expected), "甲")
        XCTAssertEqual(result.document.relations[0].id, DocumentExamples.relation(10))
        XCTAssertEqual(result.document.relations[0].source, .init(owner: DocumentExamples.task.object, position: .block(DocumentExamples.block(12))))
        XCTAssertEqual(result.document.relations[0].target,
            .fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision)))
        XCTAssertEqual(original.blocks.map(\.id), [0, 1, 2, 3].map(DocumentExamples.block))
    }

    func testScopedLocalIDsAcrossTwoTablesDoNotCollideInLocationMapping() throws {
        let original = try original()
        let baseline = ids()
        let local = try XCTUnwrap(baseline.tables[DocumentExamples.block(0)])
        let mapping = DocumentCopyIDs(blocks: baseline.blocks,
            tables: [DocumentExamples.block(0): local, DocumentExamples.block(1): local], relations: baseline.relations)
        let result = try original.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision, identities: mapping)
        for (source, target) in [(0, 10), (1, 11)] {
            let old = BodyLocation(owner: original.owner.object,
                position: .tableCell(block: DocumentExamples.block(source), row: DocumentExamples.row(0), column: DocumentExamples.column(0)))
            XCTAssertEqual(result.locations[old], .init(owner: DocumentExamples.task.object,
                position: .tableCell(block: DocumentExamples.block(target), row: DocumentExamples.row(10), column: DocumentExamples.column(10))))
        }
        XCTAssertEqual(result.locations.count, 13)
    }

    func testIncompleteDuplicateAndReusedBlockOrRelationMappingsReject() throws {
        let original = try original()
        let good = ids()
        var missing = good.blocks; missing.removeValue(forKey: DocumentExamples.block(0))
        var duplicated = good.blocks; duplicated[DocumentExamples.block(0)] = DocumentExamples.block(11)
        var reused = good.blocks; reused[DocumentExamples.block(0)] = DocumentExamples.block(0)
        var extra = good.blocks; extra[DocumentExamples.block(99)] = DocumentExamples.block(100)
        for blocks in [missing, duplicated, reused, extra] {
            XCTAssertThrowsError(try original.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision,
                identities: .init(blocks: blocks, tables: good.tables, relations: good.relations))) {
                XCTAssertEqual($0 as? DocumentValidation, .invalidCopyMap)
            }
        }
        for relations in [[:], [DocumentExamples.relation(0): DocumentExamples.relation(0)],
                          [DocumentExamples.relation(0): DocumentExamples.relation(10), DocumentExamples.relation(99): DocumentExamples.relation(11)]] {
            XCTAssertThrowsError(try original.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision,
                identities: .init(blocks: good.blocks, tables: good.tables, relations: relations))) {
                XCTAssertEqual($0 as? DocumentValidation, .invalidCopyMap)
            }
        }
        XCTAssertEqual(original.blocks.count, 4)
    }

    func testTableMapsRequireExactScopedRowsAndColumnsWithDistinctIDs() throws {
        let original = try original()
        let good = ids()
        let valid = try XCTUnwrap(good.tables[DocumentExamples.block(0)])
        let invalid: [DocumentTableCopyIDs] = [
            .init(rows: [DocumentExamples.row(0): DocumentExamples.row(10)], columns: valid.columns),
            .init(rows: [DocumentExamples.row(0): DocumentExamples.row(10), DocumentExamples.row(1): DocumentExamples.row(10)], columns: valid.columns),
            .init(rows: valid.rows, columns: [DocumentExamples.column(0): DocumentExamples.column(0), DocumentExamples.column(1): DocumentExamples.column(11)]),
            .init(rows: valid.rows, columns: [:])]
        for mapping in invalid {
            var tables = good.tables; tables[DocumentExamples.block(0)] = mapping
            XCTAssertThrowsError(try original.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision,
                identities: .init(blocks: good.blocks, tables: tables, relations: good.relations))) {
                XCTAssertEqual($0 as? DocumentValidation, .invalidCopyMap)
            }
        }
        XCTAssertThrowsError(try original.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision,
            identities: .init(blocks: good.blocks, tables: [:], relations: good.relations))) {
            XCTAssertEqual($0 as? DocumentValidation, .invalidCopyMap)
        }
    }

    func testCopyRejectsSameOwnerCrossLibraryAndUnchangedRevision() throws {
        let original = try original()
        XCTAssertThrowsError(try original.copying(to: original.owner, revision: ContractExamples.nextRevision, identities: ids())) {
            XCTAssertEqual($0 as? DocumentValidation, .copyNeedsNewOwner)
        }
        let foreign = DocumentOwner(object: .init(library: ContractExamples.otherLibrary, object: ContractExamples.task.object), kind: .record)
        XCTAssertThrowsError(try original.copying(to: foreign, revision: ContractExamples.nextRevision, identities: ids())) {
            XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: ContractExamples.library, actual: ContractExamples.otherLibrary))
        }
        XCTAssertThrowsError(try original.copying(to: DocumentExamples.task, revision: original.revision, identities: ids())) {
            XCTAssertEqual($0 as? DomainValidation, .unchangedRevision)
        }
    }

    func testCopyKeepsCurrentAndFixedReferenceChoicesAndEmptyBodyCanCopy() throws {
        let fixed = ContentReference.fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision))
        let source = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision,
            blocks: [DocumentExamples.reference(0, occurrence: 0), DocumentExamples.reference(1, occurrence: 1, target: fixed)])
        let copied = try source.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision,
            identities: .init(blocks: [DocumentExamples.block(0): DocumentExamples.block(10), DocumentExamples.block(1): DocumentExamples.block(11)],
                tables: [:], relations: [DocumentExamples.relation(0): DocumentExamples.relation(10),
                                         DocumentExamples.relation(1): DocumentExamples.relation(11)]))
        XCTAssertEqual(copied.document.relations.map(\.target), [.current(ContractExamples.resource), fixed])
        let empty = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [])
        let emptyCopy = try empty.copying(to: DocumentExamples.task, revision: ContractExamples.nextRevision,
                                         identities: .init(blocks: [:], tables: [:], relations: [:]))
        XCTAssertEqual(emptyCopy.document.blocks, [])
        XCTAssertEqual(emptyCopy.locations, [.init(owner: empty.owner.object, position: .object):
            .init(owner: DocumentExamples.task.object, position: .object)])
    }
}

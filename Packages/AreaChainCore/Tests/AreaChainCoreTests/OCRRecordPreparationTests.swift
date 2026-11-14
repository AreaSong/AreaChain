import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class OCRRecordPreparationTests: XCTestCase {
    private func completed(_ store: TemporaryTaskStore) throws -> OCRJobSnapshot {
        var job = try OCRStoreExamples.seed(store, pages: 2)
        for ordinal in 0..<2 {
            let result = try OCRExamples.result(job.definition, ordinal: ordinal, text: "page \(ordinal) 中文")
            job = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .recordPage(ordinal: ordinal, result: result))))
        }
        return job
    }
    func testExplicitNewRecordCombinesPagesWithFixedReferencesAndNeverImplicitlyWrites() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let job = try completed(store), object = DomainExamples.numberedObject(50_000)
        let instant = try DomainExamples.instant(50)
        let metadata = try RecordMetadata(reference: .init(object: object, revision: .fresh()), title: nil,
            day: .init(year: 2026, month: 11, day: 15), createdAt: instant, modifiedAt: instant)
        let request = try OCRRecordPreparation.newRecord(job: job, request: RecordPersistenceExamples.request(object.library), metadata: metadata,
            documentRevision: .fresh(), sectionTitles: ["source · page 1", "source · page 2"])
        guard case .create(let proposed) = request.mutation else { return XCTFail("必须是一条新记录") }
        XCTAssertEqual(proposed.document.blocks.count, 6); XCTAssertEqual(proposed.document.relations.count, 2)
        XCTAssertEqual(proposed.document.relations.map(\.target), job.definition.pages.map { .fixed($0.source) })
        XCTAssertTrue(proposed.document.relations.allSatisfy { $0.source.owner == object })
        XCTAssertNil(try store.readRecord(object)); XCTAssertNil(try store.resolveRecord(request.reference))
        let bound = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.record(request)))))
        XCTAssertNil(try store.readRecord(object))
        _ = try store.commitRecord(request)
        XCTAssertEqual(try store.readRecord(object), proposed)
        XCTAssertEqual(try RecordPersistenceExamples.output(XCTUnwrap(store.resolveRecord(request.reference))), proposed)
        XCTAssertEqual(try store.readOCRJob(job.definition.reference)?.bindings, bound.bindings)
    }
    func testAppendUsesInsertEditsAndExistingCASWithoutFlatteningOrOverwriting() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let job = try completed(store)
        let original = try ContentSearchExamples.record(store, blocks: [DocumentExamples.paragraph(0, "keep"), ContentSearchExamples.table()])
        let edits = try OCRRecordPreparation.appendEdits(job: job, owner: original.metadata.reference.object, sectionTitles: ["page 1", "page 2"])
        XCTAssertTrue(edits.allSatisfy { if case .insert = $0 { return true }; return false })
        let change = try RecordPersistenceExamples.edit(original, title: original.metadata.title, edits: edits)
        let request = RecordPersistenceExamples.operation(.edit(change))
        let saved = try RecordPersistenceExamples.output(store.commitRecord(request))
        XCTAssertEqual(Array(saved.document.blocks.prefix(2)), original.document.blocks)
        XCTAssertEqual(saved.document.relations.count, 2)
        XCTAssertEqual(try store.commitRecord(RecordPersistenceExamples.operation(.edit(change))), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try RecordPersistenceExamples.output(store.commitRecord(request)), saved)
    }
    func testIncompleteJobAndWrongScopeCannotPrepareImplicitPartialOrForeignRecord() throws {
        let definition = try OCRExamples.definition(pages: 2), job = try OCRExamples.create(definition)
        let metadata = try RecordPersistenceExamples.metadata(DomainExamples.numberedObject(50_000))
        XCTAssertThrowsError(try OCRRecordPreparation.newRecord(job: job, request: RecordPersistenceExamples.request(definition.reference.library),
            metadata: metadata, documentRevision: .fresh(), sectionTitles: ["1", "2"]))
        XCTAssertThrowsError(try OCRRecordPreparation.appendEdits(job: job,
            owner: .init(library: .fresh(), object: .fresh()), sectionTitles: ["1", "2"]))
    }
}

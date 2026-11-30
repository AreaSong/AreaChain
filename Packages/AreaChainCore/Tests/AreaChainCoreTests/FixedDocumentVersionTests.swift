import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class FixedDocumentVersionTests: XCTestCase {
    func testPrimitiveTaskVersionsSurviveCloseAndCannotBeOpenedAsAnotherObject() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let original = try seedPrimitive(first, index: 601, title: "Earlier title")
        let other = try seedPrimitive(first, index: 602, title: "Another task")
        let current = try rewritePrimitive(original.document, in: first)
        try first.close()
        let store = try fixture.open(); defer { try? store.close() }
        let fixed = try store.readLocation(.fixed(original.document.version), position: .object)
        XCTAssertEqual(fixed.object.document, original.document)
        XCTAssertEqual(try store.readLocation(.current(original.document.owner.object), position: .object).object.document, current)
        let wrong = ContentReference.fixed(.init(object: other.document.owner.object, contentRevision: current.revision))
        XCTAssertThrowsError(try store.readLocation(wrong, position: .object)) {
            XCTAssertEqual($0 as? DocumentObjectReadError, .versionUnavailable)
        }
        let outside = ObjectRef(library: .fresh(), object: original.document.owner.object.object)
        let crossLibrary = ContentReference.fixed(.init(object: outside, contentRevision: original.document.revision))
        XCTAssertThrowsError(try store.readLocation(crossLibrary, position: .object)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
    }

    func testRecordCurrentTitleAndLinksAreIndependentOfTheFixedBodyAndTombstone() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let record = try RecordPersistenceExamples.snapshot(70, title: "Earlier name")
        try create(record, in: store)
        let edit = try RecordPersistenceExamples.edit(record, title: "Current name",
            edits: [.replaceText(record.document.blocks[0].id, "New body")])
        let request = RecordPersistenceExamples.operation(.edit(edit))
        let latest = try RecordPersistenceExamples.output(store.commitRecord(request))
        let beforeReplay = try issuedCount(store)
        XCTAssertEqual(try RecordPersistenceExamples.output(store.commitRecord(request)), latest)
        XCTAssertEqual(try issuedCount(store), beforeReplay)
        let fixed = ContentReference.fixed(record.document.version)
        let position = BodyLocation.Position.block(record.document.blocks[0].id)
        let located = try store.readLocation(fixed, position: position)
        XCTAssertEqual(located.object.title, "Current name")
        XCTAssertEqual(located.object.document, record.document)
        let tombstone = try changeRecycled(latest, true, in: store)
        XCTAssertThrowsError(try store.readLocation(fixed, position: position)) {
            XCTAssertEqual($0 as? DocumentObjectReadError, .missingObject)
        }
        XCTAssertNil(try store.readObjectDocument(record.document.owner.object))
        _ = try changeRecycled(tombstone, false, in: store)
        XCTAssertEqual(try store.readLocation(fixed, position: position), located)
        XCTAssertEqual(try issuedCount(store), beforeReplay)
    }

    func testFailureAfterDocumentWriteRollsBackVersionAndRequestTogether() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try RecordPersistenceExamples.snapshot(71, title: "Original")
        try create(original, in: store)
        let edit = try RecordPersistenceExamples.edit(original, title: "Edited",
            edits: [.replaceText(original.document.blocks[0].id, "Never issued")])
        let request = RecordPersistenceExamples.operation(.edit(edit))
        let expectedCount = try issuedCount(store)
        try fixture.sql("CREATE TRIGGER fail_after_document BEFORE INSERT ON requests BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try RecordPersistenceExamples.output(store.commitRecord(request)))
        XCTAssertEqual(try store.readRecord(original.document.owner.object), original)
        XCTAssertEqual(try issuedCount(store), expectedCount)
        XCTAssertNil(try store.resolveRecord(request.reference))
        let attempted = ContentReference.fixed(.init(object: original.document.owner.object, contentRevision: edit.documentContext.newRevision))
        XCTAssertThrowsError(try store.readLocation(attempted, position: .object)) {
            XCTAssertEqual($0 as? DocumentObjectReadError, .versionUnavailable)
        }
    }

    func testCorruptPrimitiveHistoryFailsFixedReadAndAdmissionButDoesNotInventMissingVersion() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let original = try seedPrimitive(store, index: 603, title: "Primitive")
        let current = try rewritePrimitive(original.document, in: store)
        try replaceStoredPayload(original.document.version, with: Data("malformed stored document".utf8), in: store)
        XCTAssertEqual(try store.readLocation(.current(original.document.owner.object), position: .object).object.document, current)
        XCTAssertThrowsError(try store.readLocation(.fixed(original.document.version), position: .object)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        try store.close()
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testPersistedHistoryMustMatchOriginalRequestEvenWhenMetadataAndVersionAppearValid() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try RecordPersistenceExamples.snapshot(72, title: "Original")
        try create(original, in: store)
        let change = try RecordPersistenceExamples.edit(original, title: "Current",
            edits: [.replaceText(original.document.blocks[0].id, "Real current")])
        _ = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(change))))
        let forged = try ContentDocument(owner: original.document.owner, revision: original.document.revision,
            blocks: [DocumentExamples.paragraph(0, "Different historical body")])
        try replaceStoredPayload(original.document.version, with: TaskSnapshotCoding.encodeCanonicalDocument(forged), in: store)
        XCTAssertThrowsError(try store.readLocation(.fixed(original.document.version), position: .object)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    private func seedPrimitive(_ store: TemporaryTaskStore, index: Int, title: String) throws -> TaskAggregateSnapshot {
        let value = try TaskAggregateExamples.snapshot(index, title: title)
        try store.createTask(value.definition, occurrence: value.occurrence)
        try store.createDocument(value.document)
        return value
    }

    private func rewritePrimitive(_ original: ContentDocument, in store: TemporaryTaskStore) throws -> ContentDocument {
        let context = DocumentEditContext(owner: original.owner, expectedRevision: original.revision, newRevision: .fresh())
        return try store.applyDocument([.replaceText(original.blocks[0].id, "Later task description")], context: context).document
    }

    private func create(_ value: RecordAggregateSnapshot, in store: TemporaryTaskStore) throws {
        _ = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.create(value))))
    }

    private func issuedCount(_ store: TemporaryTaskStore) throws -> Int? {
        try store.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM issued_content_revisions WHERE kind='document'") }
    }

    private func changeRecycled(_ record: RecordAggregateSnapshot, _ recycled: Bool, in store: TemporaryTaskStore) throws -> RecordAggregateSnapshot {
        let request = RecordPersistenceExamples.operation(.setRecycled(.init(expected: record.metadata.reference,
            newRevision: .fresh(), modifiedAt: record.metadata.modifiedAt, recycled: recycled, effectiveAt: record.metadata.modifiedAt)))
        return try RecordPersistenceExamples.output(store.commitRecord(request))
    }

    private func replaceStoredPayload(_ version: ContentVersionRef, with bytes: Data, in store: TemporaryTaskStore) throws {
        try store.queue.write { db in
            try db.execute(sql: "UPDATE issued_content_revisions SET document_payload=? WHERE kind='document' AND object=? AND revision=?",
                arguments: [bytes, version.object.object.rawValue.uuidString, version.contentRevision.rawValue.uuidString])
        }
    }
}

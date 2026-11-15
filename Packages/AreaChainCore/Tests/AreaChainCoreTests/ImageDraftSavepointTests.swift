import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import LocalData
import TaskStoreCoding
import XCTest

final class ImageDraftSavepointTests: XCTestCase {
    func testStampUsesTheActualPersistedFormalSavepointAndDoesNotSortUUIDs() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), snapshot = try draft(source)
        XCTAssertEqual(try store.saveImageEditDraft(snapshot, expectedRevision: nil), .saved(snapshot))
        let restored = try XCTUnwrap(store.readImageEditDraft(snapshot.reference))
        XCTAssertEqual(restored.stamp.previousSavepoint.generation, snapshot.body.publishedGeneration)
        XCTAssertEqual(restored.stamp.previousSavepoint.operations, snapshot.body.history.publishedOperations)
        XCTAssertEqual(restored.stamp.generation, snapshot.body.generation)
        XCTAssertEqual(try ImageEditDraftCoding.snapshot(from: ImageEditDraftCoding.encode(snapshot)), snapshot)
        let base = try ImageEditExamples.input(source)
        let input = try ImageEditPreparationInput(reference: base.reference, definition: restored.body.definition, encoding: .png,
            target: base.target, filename: base.filename, renderEvidence: base.renderEvidence, draftStamp: restored.stamp)
        _ = try store.prepareImageEdit(input, bytes: ImageEditExamples.Source())
        XCTAssertEqual(try store.readImageEdit(input.reference)?.input.draftStamp, restored.stamp)
        XCTAssertEqual(try ImageEditJournalCoding.input(from: ImageEditJournalCoding.encode(input)), input)
    }
    func testSameRequestCannotReplaceEitherThePreviousGenerationOrItsCompleteOperationList() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), snapshot = try draft(source), base = try ImageEditExamples.input(source)
        let original = try input(base, stamp: snapshot.stamp)
        _ = try store.prepareImageEdit(original, bytes: ImageEditExamples.Source())
        let previous = snapshot.stamp.previousSavepoint
        let changed = [ImageEditDraftSavepoint(generation: UUID(), operations: previous.operations),
            ImageEditDraftSavepoint(generation: previous.generation, operations: [])]
        for before in changed {
            let stamp = ImageEditDraftStamp(reference: snapshot.reference, revision: snapshot.revision,
                generation: snapshot.body.generation, previousSavepoint: before)
            let replacement = try input(base, stamp: stamp)
            XCTAssertNotEqual(replacement, original)
            XCTAssertNotEqual(try ImageEditJournalCoding.encode(replacement), try ImageEditJournalCoding.encode(original))
            let poison = ImageEditExamples.Source(poison: true)
            XCTAssertEqual(try store.prepareImageEdit(replacement, bytes: poison), .rejected(.requestIdentityMismatch))
            XCTAssertEqual(poison.reads, 0)
        }
    }
    func testPreviousSavepointTextRetainsLiteralUTF8AndInvalidCoordinatesAreRejected() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), base = try ImageEditExamples.input(source)
        func stamp(_ text: String) throws -> ImageEditDraftStamp {
            let overlay = try ImageTextOverlay(text: text, rect: .init(x: 0, y: 0, width: 4, height: 3),
                fontPostScriptName: "Menlo-Regular", fontSize: 1, color: .init(red: 0, green: 0, blue: 0, alpha: 255))
            let reference = ImageEditDraftRef(library: source.metadata.reference.object.library,
                draft: .init(rawValue: UUID(uuidString: "10000000-0000-4000-8000-000000000001")!))
            return .init(reference: reference,
                revision: .init(rawValue: UUID(uuidString: "10000000-0000-4000-8000-000000000002")!),
                generation: UUID(uuidString: "10000000-0000-4000-8000-000000000003")!,
                previousSavepoint: .init(generation: UUID(uuidString: "10000000-0000-4000-8000-000000000004")!, operations: [.text(overlay)]))
        }
        let first = try input(base, stamp: stamp("é")), second = try input(base, stamp: stamp("e\u{301}"))
        XCTAssertNotEqual(first, second); XCTAssertNotEqual(try ImageEditJournalCoding.encode(first), try ImageEditJournalCoding.encode(second))
        let bad = ImageEditDraftStamp(reference: try stamp("x").reference, revision: .fresh(), generation: UUID(),
            previousSavepoint: .init(generation: UUID(), operations: [.crop(try .init(x: 0, y: 0, width: 99, height: 99))]))
        XCTAssertThrowsError(try input(base, stamp: bad))
    }
    func testOldPreparedStampWithoutTheFrozenPreviousSavepointIsRejectedWithoutChangingItsDatabase() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), snapshot = try draft(source), base = try ImageEditExamples.input(source)
        let input = try self.input(base, stamp: snapshot.stamp)
        _ = try store.prepareImageEdit(input, bytes: ImageEditExamples.Source())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: ImageEditJournalCoding.encode(input)) as? [String: Any])
        var stamp = try XCTUnwrap(object["draft"] as? [String: Any]); stamp.removeValue(forKey: "previousSavepoint"); object["draft"] = stamp
        let old = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertThrowsError(try ImageEditJournalCoding.input(from: old))
        let connection = try DatabaseQueue(path: fixture.url.path)
        defer { try? connection.close() }
        try connection.write { db in try db.execute(sql: "UPDATE resource_outputs SET input=? WHERE purpose='imageEdit'", arguments: [old]) }
        let main = try Data(contentsOf: fixture.url), walURL = URL(fileURLWithPath: fixture.url.path + "-wal"), wal = try Data(contentsOf: walURL)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try Data(contentsOf: fixture.url), main); XCTAssertEqual(try Data(contentsOf: walURL), wal)
    }
    private func input(_ base: ImageEditPreparationInput, stamp: ImageEditDraftStamp) throws -> ImageEditPreparationInput {
        try .init(reference: base.reference, definition: base.definition, encoding: base.encoding, target: base.target,
            filename: base.filename, renderEvidence: base.renderEvidence, draftStamp: stamp)
    }
    private func draft(_ source: ResourceSnapshot) throws -> ImageEditDraftSnapshot {
        let body = try ImageEditDraftBody(baseline: source, definition: ImageEditExamples.input(source).definition,
            history: .init(publishedOperations: [.rotateClockwise90], undoOperations: [], redoOperations: []),
            generation: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
            publishedGeneration: UUID(uuidString: "FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF")!, fields: .init([:]), command: nil)
        return try .init(reference: .init(library: source.metadata.reference.object.library, draft: .fresh()), revision: .fresh(), body: body)
    }
}

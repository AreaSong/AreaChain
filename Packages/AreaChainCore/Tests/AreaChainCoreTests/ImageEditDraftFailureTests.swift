import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class ImageEditDraftFailureTests: XCTestCase {
    func testDraftFailureKeepsPriorInputsAndDoesNotAcknowledgeTheNewGeneration() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), original = try draft(source)
        _ = try store.saveImageEditDraft(original, expectedRevision: nil)
        let later = try draft(source, reference: original.reference)
        try fixture.sql("CREATE TRIGGER fail_draft BEFORE UPDATE ON image_drafts BEGIN SELECT RAISE(ABORT,'fixture'); END")
        XCTAssertThrowsError(try store.saveImageEditDraft(later, expectedRevision: original.revision))
        XCTAssertEqual(try store.readImageEditDraft(original.reference), original)
        XCTAssertNotEqual(later.body.generation, original.body.generation)
        try fixture.sql("DROP TRIGGER fail_draft")
        XCTAssertEqual(try store.saveImageEditDraft(later, expectedRevision: original.revision), .saved(later))
    }
    func testDraftCommitBusyIsUnknownUntilReadAndNeverPretendsTheLocalInputWasSaved() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let source = try ImageEditExamples.source(store), snapshot = try draft(source)
        let reader = try DatabaseQueue(path: fixture.url.path), entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            _ = try? reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM image_drafts"); entered.signal()
                guard release.wait(timeout: .now() + 10) == .success else { throw TaskPersistenceError.unavailable }
            }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 10) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(try store.saveImageEditDraft(snapshot, expectedRevision: nil), .indeterminate(snapshot.stamp))
        XCTAssertNil(try store.readImageEditDraft(snapshot.reference))
        XCTAssertFalse(snapshot.body.fields.values[.text]!.isEmpty)
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 10), .success); finished = true
        XCTAssertEqual(try store.saveImageEditDraft(snapshot, expectedRevision: nil), .saved(snapshot))
        XCTAssertEqual(try store.readImageEditDraft(snapshot.reference)?.body.generation, snapshot.body.generation)
    }
    func testWrongScopeCorruptDraftAndInvalidCursorSizeAreNotEmptyRecoveryLists() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), snapshot = try draft(source)
        _ = try store.saveImageEditDraft(snapshot, expectedRevision: nil)
        XCTAssertThrowsError(try store.readImageEditDraft(.init(library: .fresh(), draft: snapshot.reference.draft))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
        XCTAssertThrowsError(try store.listImageEditDrafts(limit: 0))
        try fixture.sql("UPDATE image_drafts SET payload=x'0001'")
        XCTAssertThrowsError(try store.listImageEditDrafts(limit: 10)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }
    private func draft(_ source: ResourceSnapshot, reference: ImageEditDraftRef? = nil) throws -> ImageEditDraftSnapshot {
        let body = try ImageEditDraftBody(baseline: source, definition: ImageEditExamples.input(source).definition,
            history: .init(publishedOperations: [], undoOperations: [], redoOperations: []), generation: UUID(), publishedGeneration: UUID(),
            fields: .init([.text: "unrendered unique input", .format: ""]), command: nil)
        return try .init(reference: reference ?? .init(library: source.metadata.reference.object.library, draft: .fresh()), revision: .fresh(), body: body)
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ImageEditDraftPersistenceTests: XCTestCase {
    func testUnrenderedDraftReopensWithRawInputOriginalBaselineAndSeparatePublicationSavepoint() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let source = try ImageEditExamples.source(store), snapshot = try draft(source)
        XCTAssertEqual(try store.saveImageEditDraft(snapshot, expectedRevision: nil), .saved(snapshot))
        XCTAssertEqual(try store.listImageEdits(limit: 10).items, [])
        XCTAssertEqual(try store.readResource(source.metadata.reference.object), source)
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let restored = try XCTUnwrap(reopened.readImageEditDraft(snapshot.reference))
        XCTAssertEqual(restored, snapshot); XCTAssertEqual(try reopened.listImageEditDrafts(limit: 10).items, [snapshot])
        XCTAssertEqual(restored.body.fields.values[.text], "/task create never execute\n中文未追加")
        XCTAssertEqual(restored.body.fields.values[.rect], "not yet valid")
        XCTAssertEqual(restored.body.command?.text, "/image text incomplete")
        XCTAssertEqual(restored.body.history.publishedOperations, [])
        XCTAssertNotEqual(restored.body.generation, restored.body.publishedGeneration)
        XCTAssertEqual(try reopened.listTasks(limit: 10, after: nil).items.count, 0)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 1)
    }
    func testExternalDraftCASConflictDoesNotRebaseAndSameRevisionCannotChangeItsPayload() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let source = try ImageEditExamples.source(first), original = try draft(source)
        _ = try first.saveImageEditDraft(original, expectedRevision: nil)
        let remote = try draft(source, reference: original.reference, fields: [.text: "remote input"])
        XCTAssertEqual(try second.saveImageEditDraft(remote, expectedRevision: original.revision), .saved(remote))
        let local = try draft(source, reference: original.reference, fields: [.text: "local preserved"])
        XCTAssertEqual(try first.saveImageEditDraft(local, expectedRevision: original.revision), .conflict(remote))
        XCTAssertEqual(local.body.fields.values[.text], "local preserved")
        let wrong = try ImageEditDraftSnapshot(reference: remote.reference, revision: remote.revision, body: local.body)
        XCTAssertEqual(try first.saveImageEditDraft(wrong, expectedRevision: remote.revision), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try first.readImageEditDraft(original.reference), remote)
    }
    func testDraftDurabilityAdvancesInputGenerationWithoutClaimingAResourcePublication() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), first = try draft(source)
        _ = try store.saveImageEditDraft(first, expectedRevision: nil)
        let old = first.body, generation = UUID()
        let body = try ImageEditDraftBody(baseline: old.baseline, definition: old.definition, history: old.history,
            generation: generation, publishedGeneration: old.publishedGeneration, fields: old.fields,
            command: .init(text: old.command!.text, generation: UUID()))
        let second = try ImageEditDraftSnapshot(reference: first.reference, revision: .fresh(), body: body)
        XCTAssertEqual(try store.saveImageEditDraft(second, expectedRevision: first.revision), .saved(second))
        let stored = try XCTUnwrap(store.readImageEditDraft(first.reference))
        XCTAssertEqual(stored.body.generation, generation)
        XCTAssertEqual(stored.body.publishedGeneration, old.publishedGeneration)
        XCTAssertEqual(stored.body.history.publishedOperations, old.history.publishedOperations)
        XCTAssertNotEqual(stored.body.command?.generation, old.command?.generation)
        let noChange = try ImageEditDraftSnapshot(reference: first.reference, revision: .fresh(), body: body)
        XCTAssertEqual(try store.saveImageEditDraft(noChange, expectedRevision: second.revision), .unchanged(second))
        XCTAssertEqual(try store.readResource(source.metadata.reference.object), source)
    }
    func testDiscardTombstonePreventsLateCreateAndDoesNotEraseTheFrozenPreparedOutput() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), snapshot = try draft(source)
        _ = try store.saveImageEditDraft(snapshot, expectedRevision: nil)
        let base = try ImageEditExamples.input(source)
        let input = try ImageEditPreparationInput(reference: base.reference, definition: snapshot.body.definition, encoding: .png,
            target: base.target, filename: base.filename, renderEvidence: base.renderEvidence, draftStamp: snapshot.stamp)
        _ = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        let removal = try ImageEditDraftRemoval(reference: snapshot.reference, expectedRevision: snapshot.revision, revision: .fresh())
        XCTAssertEqual(try store.removeImageEditDraft(removal), .removed(removal.revision))
        XCTAssertEqual(try store.removeImageEditDraft(removal), .removed(removal.revision))
        XCTAssertNil(try store.readImageEditDraft(snapshot.reference)); XCTAssertEqual(try store.listImageEditDrafts(limit: 10).items, [])
        XCTAssertEqual(try store.saveImageEditDraft(snapshot, expectedRevision: nil), .conflict(nil))
        XCTAssertEqual(try store.readImageEdit(input.reference)?.input.draftStamp, snapshot.stamp)
        let output = try ResourceExamples.output(store.publishImageEdit(input.reference))
        XCTAssertEqual(try store.readImageEditOutput(output.content.reference)?.input, input)
    }
    private func draft(_ source: ResourceSnapshot, reference: ImageEditDraftRef? = nil,
                       fields: [ImageEditDraftField: String]? = nil) throws -> ImageEditDraftSnapshot {
        let definition = try ImageEditExamples.input(source).definition
        let raw: [ImageEditDraftField: String] = fields ?? [.rect: "not yet valid", .color: "#incomplete", .text: "/task create never execute\n中文未追加",
            .font: "Menlo-Regular", .size: "", .points: "1,", .stroke: "", .head: "", .headWidth: "", .format: "", .copyName: "new name input"]
        let body = try ImageEditDraftBody(baseline: source, definition: definition,
            history: .init(publishedOperations: [], undoOperations: [[]], redoOperations: [definition.operations]), generation: UUID(),
            publishedGeneration: UUID(), fields: .init(raw), command: .init(text: "/image text incomplete", generation: UUID()))
        return try .init(reference: reference ?? .init(library: source.metadata.reference.object.library, draft: .fresh()), revision: .fresh(), body: body)
    }
}

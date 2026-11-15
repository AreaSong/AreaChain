import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditDraftPersistenceTests {
    @Test func unrenderedRawFieldsHistoryAndFixedSourceRestoreWithoutExecutingOrReplacingLaterCommands() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let bytes = try fixture.image()
        let saved = try await fixture.importFile(fixture.file("durable-draft.png", bytes), name: "Draft source")
        let session = makeSession(fixture)
        try session.open(saved.content.reference); await session.work?.value
        let draft = try #require(session.activeDraft)
        try session.append(.rotateClockwise90)
        try session.append(.rotateClockwise90)
        try session.undo()
        draft.setField(.rect, "invalid raw rectangle")
        draft.setField(.text, "/task create --title DATA ONLY\n中文")
        draft.setField(.format, "")
        session.commandBuffer.text = "/image crop --rect unfinished"
        session.captureCommandInput()
        let flushed = await session.flushDrafts()
        #expect(flushed)
        #expect(draft.isDurable && draft.preview == nil && session.prepareToClose())
        let reference = draft.reference
        let definition = try draft.definition()
        let countBefore = try fixture.task.store.listResources(limit: 10, after: nil).items.count
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let buffer = CoreCommandBuffer(); buffer.text = "later unrelated object input"
        let restored = CoreImageEditSession(resources: reopened, library: fixture.task.library, commandBuffer: buffer,
            publications: .init(port: reopened), draftPersistence: .init(port: reopened))
        try restored.listDrafts(); await restored.work?.value
        #expect(restored.storedDrafts.map(\.reference) == [reference])
        try restored.restoreDraft(reference); await restored.work?.value
        let value = try #require(restored.activeDraft)
        let restoredDefinition = try value.definition()
        #expect(restoredDefinition == definition && value.source == saved.content.reference && value.baseline == saved)
        #expect(value.field(.rect) == "invalid raw rectangle" && value.field(.format).isEmpty)
        #expect(value.field(.text) == "/task create --title DATA ONLY\n中文" && value.canUndo && value.canRedo)
        #expect(buffer.text == "later unrelated object input")
        #expect(throws: CoreImageEditSessionFailure.conflictingDraft) { try restored.restoreCommand() }
        buffer.text = ""; try restored.restoreCommand()
        #expect(buffer.text == "/image crop --rect unfinished")
        let countAfter = try reopened.listResources(limit: 10, after: nil).items.count
        let original = try reopened.openResource(.fixed(saved.content.reference))
        #expect(countAfter == countBefore && original.bytes == bytes)
        let outputs = try reopened.listImageEdits(limit: 10, after: nil)
        #expect(outputs.items.isEmpty)
    }
    @Test func synchronousDraftSaveFreezesOldRawInputAndLateInputCanBeSavedAgain() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("late-draft.png", fixture.image()), name: "Late draft source")
        let loaded = try CoreImageEditSourceLoader(resources: fixture.task.store).open(saved.content.reference,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let draft = try CoreImageEditDraft(source: saved.content.reference, originalSize: loaded.normalizedSize, baseline: loaded.baseline)
        let persistence = CoreImageEditDraftPersistence(port: fixture.task.store)
        draft.setField(.text, "old raw text")
        try persistence.beginSave(draft)
        draft.setField(.text, "later raw text")
        try await persistence.save(draft)
        let first = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(first?.body.fields.values[.text] == "old raw text" && draft.field(.text) == "later raw text" && !draft.isDurable)
        try persistence.beginSave(draft); try await persistence.save(draft)
        let second = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(second?.body.fields.values[.text] == "later raw text" && draft.isDurable)
    }
    @Test func externalDraftRevisionNeverRebasesDirtyInputAndDiscardUsesTheOriginalCAS() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("cas-draft.png", fixture.image()), name: "Draft CAS source")
        let session = makeSession(fixture)
        try session.open(saved.content.reference); await session.work?.value
        let draft = try #require(session.activeDraft)
        draft.setField(.text, "A"); _ = await session.flushDrafts()
        let old = try #require(draft.persisted)
        let externalDraft = CoreImageEditDraft(restoring: old); externalDraft.setField(.text, "external C")
        let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? external.close() }
        let changed = try externalDraft.snapshot()
        let outcome = try external.saveImageEditDraft(changed, expectedRevision: old.revision)
        guard case .saved = outcome else { Issue.record("Expected actual external draft write"); return }
        draft.setField(.text, "local B"); _ = await session.flushDrafts()
        #expect(session.draftPersistenceMessage == "image.edit.draft.conflict" && draft.field(.text) == "local B" && draft.persisted == old)
        try session.discardSelected(); await session.work?.value
        #expect(session.messageKey == "image.edit.draft.conflict" && session.activeDraft === draft)
        let current = try external.readImageEditDraft(old.reference)
        #expect(current == changed)
    }
    private func makeSession(_ fixture: CoreResourceWorkspaceFixture) -> CoreImageEditSession {
        .init(resources: fixture.task.store, library: fixture.task.library, commandBuffer: fixture.task.session.commandBuffer,
            publications: .init(port: fixture.task.store), draftPersistence: .init(port: fixture.task.store))
    }
}

import ApplicationCore
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditCloseTests {
    @Test func aDurableOwnedImageCommandClosesWithoutAcknowledgementWhileOtherContextsAndNewGenerationsStayProtected() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("close-command.png", fixture.image()), name: "Owned image command")
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, draftPersistence: .init(port: fixture.task.store))
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.task.store,
            resources: fixture.resources, imageEdits: images)
        defer { workspace.dismissPreview() }
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        try images.append(.rotateClockwise90)
        let command = "/image crop --rect unfinished input"
        fixture.task.session.commandDraft = command
        let first = await images.flushDrafts(); #expect(first)
        let draft = try #require(images.activeDraft)
        #expect(draft.command?.text == command && draft.isDurable)
        let oldProof = try #require(images.durableCommandCloseProof)
        #expect(workspace.prepareToClose())
        #expect(fixture.task.session.commandDraft == command)
        images.closeEditor()
        #expect(!oldProof.matches(fixture.task.session.commandBuffer, library: fixture.task.library))
        #expect(!workspace.prepareToClose())
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        #expect(workspace.prepareToClose())
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        fixture.task.session.commandDraft = "/task create unsubmitted other-owner text"
        #expect(!workspace.prepareToClose())
        fixture.task.session.commandDraft = command
        #expect(!oldProof.matches(fixture.task.session.commandBuffer, library: fixture.task.library))
        #expect(!workspace.prepareToClose())
        _ = await images.flushDrafts()
        fixture.task.session.createTitle = "Unique task input"
        #expect(!workspace.prepareToClose())
        fixture.task.session.createTitle = ""
        #expect(workspace.prepareToClose())
        let records = try fixture.task.store.listRecords(limit: 10, after: nil)
        let tasks = try fixture.task.store.listTasks(limit: 10, after: nil)
        #expect(records.items.isEmpty && tasks.items.isEmpty && fixture.task.session.commandDraft == command)
        let stored = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(stored?.body.command?.text == command)
    }
    @Test(arguments: ["/task create unsubmitted data", "/imageX crop not-image-family", "/image reso", "/image restore-commanX"])
    func aStoredNonImageCommandCannotBecomeAnImageCloseExemption(command: String) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("wrong-family.png", fixture.image()), name: "Command family source")
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, draftPersistence: .init(port: fixture.task.store))
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.task.store,
            resources: fixture.resources, imageEdits: images)
        defer { workspace.dismissPreview() }
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        _ = await images.flushDrafts()
        let draft = try #require(images.activeDraft), original = try #require(draft.persisted)
        fixture.task.session.commandDraft = command
        let captured = fixture.task.session.commandBuffer.capture(command)
        let body = try ImageEditDraftBody(baseline: original.body.baseline, definition: original.body.definition,
            history: original.body.history, generation: UUID(), publishedGeneration: original.body.publishedGeneration,
            fields: original.body.fields, command: .init(text: captured.source, generation: captured.generation))
        let snapshot = try ImageEditDraftSnapshot(reference: original.reference, revision: .fresh(), body: body)
        let outcome = try fixture.task.store.saveImageEditDraft(snapshot, expectedRevision: original.revision)
        guard case .saved = outcome else { Issue.record("Expected actual stored raw command"); return }
        try images.restoreDraft(original.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        #expect(fixture.task.session.commandBuffer.matches(captured))
        #expect(images.activeDraft?.command?.text == command && images.activeDraft?.isDurable == true)
        #expect(!workspace.prepareToClose())
        #expect(fixture.task.session.commandDraft == command)
    }

}

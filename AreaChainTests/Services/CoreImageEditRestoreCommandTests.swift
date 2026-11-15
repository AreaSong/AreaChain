import ApplicationCore
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditRestoreCommandTests {
    @Test(arguments: ["/image restore-command", "/图片 恢复命令原文"])
    func typingTheRestoreControlCommandCannotReplaceTheValidSavedCommandWithItsIntermediatePrefix(control: String) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("restore-command.png", fixture.image()), name: "Restored command source")
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, draftPersistence: .init(port: fixture.task.store))
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.task.store,
            resources: fixture.resources, imageEdits: images)
        defer { workspace.dismissPreview() }
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        let draft = try #require(images.activeDraft), savedCommand = "/image rotate"
        fixture.task.session.commandDraft = savedCommand
        _ = await images.flushDrafts()
        #expect(draft.command?.text == savedCommand && draft.isDurable && draft.operations.isEmpty)
        fixture.task.session.commandDraft = ""
        for character in control {
            fixture.task.session.commandDraft.append(character)
            #expect(draft.command?.text == savedCommand)
        }
        #expect(fixture.task.session.commandDraft == control)
        #expect(!fixture.task.session.submitCommand())
        #expect(fixture.task.session.commandDraft == savedCommand && draft.operations.isEmpty)
        let before = try fixture.task.store.listResources(limit: 10, after: nil)
        let tasks = try fixture.task.store.listTasks(limit: 10, after: nil)
        #expect(before.items.count == 1 && tasks.items.isEmpty)
        #expect(fixture.task.session.submitCommand())
        #expect(draft.operations == [.rotateClockwise90])
        _ = await images.flushDrafts()
    }
}

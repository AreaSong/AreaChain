import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditActionTests {
    @Test func fullCommandsDefaultToLosslessPNGAndDistinguishSavingTheObjectFromCreatingACopy() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("image-command.png", fixture.image()), name: "Command image")
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: fixture.task.store))
        let workspace = makeWorkspace(fixture, images)
        #expect(!command("/image open \"Command image\"", fixture))
        await images.work?.value; await workspace.resourcePreviewWork?.value
        let draft = try #require(images.activeDraft)
        #expect(draft.source == source.content.reference && workspace.resourcePreview?.read?.content.reference == source.content.reference)
        #expect(command("/image rotate", fixture))
        #expect(command("/image crop --rect 0,0,3,4", fixture))
        let missing = "/image save-copy --name \"Explicit result\" --format unknown"
        #expect(!command(missing, fixture))
        #expect(fixture.task.session.commandDraft == missing && images.pendingReferences.isEmpty)
        #expect(!command("/image save-copy --name \"Explicit result\"", fixture))
        await images.work?.value
        #expect(images.messageKey == "image.edit.saved")
        let page = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let saved = try #require(page.items.first)
        #expect(page.items.count == 1 && saved.input.definition.source == source.content.reference)
        let expectedSize = try ImagePixelSize(width: 3, height: 4)
        #expect(saved.input.definition.outputSize == expectedSize)
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(resources.items.count == 2 && saved.input.target.metadata.name == "Explicit result")
        #expect(!command("/image save", fixture)); await images.work?.value
        let updated = try fixture.task.store.readResource(source.metadata.reference.object)
        #expect(updated?.content.reference != source.content.reference && updated?.metadata.reference.object == source.metadata.reference.object)
        let fixed = try fixture.task.store.openResource(.fixed(source.content.reference))
        let current = try fixture.task.store.openResource(.current(source.metadata.reference.object))
        #expect(fixed.content == source.content && current.content == updated?.content)
        #expect(!command("/image drafts", fixture)); await images.work?.value
        #expect(images.storedDrafts.contains { $0.reference == draft.reference })
        #expect(!workspace.invokeImageEdit(.rotate, input: .init(previewID: UUID(), draftID: draft.id)))
        let flushed = await images.flushDrafts(); #expect(flushed)
    }
    @Test(arguments: ["clean", "dirty", "ABA"])
    func updateReceiptSynchronizesOnlyTheOwnedCleanResourceEditor(mode: String) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("editor-ack.png", fixture.image()), name: "Image metadata editor")
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store), renderer: { plan, input, budget in
                barrier.pause(); return try CoreImageEditRenderer().render(plan, input: input, budget: budget)
            })
        let workspace = makeWorkspace(fixture, images)
        #expect(fixture.resources.open(source.metadata.reference.object))
        let metadata = try #require(fixture.resources.activeDraft)
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        try images.append(.rotateClockwise90)
        #expect(!workspace.invokeImageEdit(.saveNewVersion, input: .init(format: .png)))
        try await barrier.wait()
        if mode != "clean" { metadata.name = "later metadata" }
        if mode == "ABA" { metadata.name = source.metadata.name }
        barrier.release(); await images.work?.value
        let storedValue = try fixture.task.store.readResource(source.metadata.reference.object)
        let stored = try #require(storedValue)
        #expect(images.messageKey == "image.edit.saved" && stored.content.reference != source.content.reference)
        #expect(fixture.resources.activeDraft === metadata)
        if mode == "clean" { #expect(metadata.baseline == stored && !metadata.isDirty) }
        else {
            #expect(metadata.baseline == source)
            #expect(metadata.name == (mode == "ABA" ? source.metadata.name : "later metadata"))
        }
    }
    @Test func aNewResourcePreviewInvalidatesAnOlderImageReadBeforeItCanRevealItsFixedSource() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let first = try await fixture.importFile(fixture.file("first-image.png", fixture.image()), name: "Old image read")
        let second = try await fixture.importFile(fixture.file("second-image.png", fixture.image()), name: "New resource intent")
        let port = ImageEditHeldSource(fixture.task.store, reference: first.content.reference)
        defer { port.barrier.release() }
        let images = CoreImageEditSession(resources: port, library: fixture.task.library, commandBuffer: fixture.task.session.commandBuffer)
        let workspace = makeWorkspace(fixture, images)
        #expect(!command("/image open \"Old image read\"", fixture))
        try await port.barrier.wait()
        workspace.startResourcePreview(.fixed(second.content.reference)); await workspace.resourcePreviewWork?.value
        let id = workspace.resourcePreview?.id
        port.barrier.release(); await images.work?.value
        #expect(images.activeDraft == nil && workspace.resourcePreview?.id == id)
        #expect(workspace.resourcePreview?.read?.content.reference == second.content.reference)
    }
    private func makeWorkspace(_ fixture: CoreResourceWorkspaceFixture, _ images: CoreImageEditSession) -> CoreWorkspaceSession {
        .init(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, imageEdits: images)
    }
    private func command(_ text: String, _ fixture: CoreResourceWorkspaceFixture) -> Bool {
        fixture.task.session.commandDraft = text; return fixture.task.session.submitCommand()
    }
}

private final class ImageEditHeldSource: ResourcePersistencePort, @unchecked Sendable {
    let store: any ResourcePersistencePort
    let reference: ContentVersionRef
    let barrier = CoreSearchBarrier()
    init(_ store: any ResourcePersistencePort, reference: ContentVersionRef) { self.store = store; self.reference = reference }
    func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead {
        let read = try store.openResourceVersion(reference)
        if reference == self.reference { barrier.pause() }; return read
    }
    func openResource(_ reference: ContentReference) throws -> ResourceRead { try store.openResource(reference) }
    func readResource(_ object: ObjectRef) throws -> ResourceSnapshot? { try store.readResource(object) }
    func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot { try store.readResourceTarget(lookup) }
    func listResources(limit: Int, after: ObjectID?) throws -> ResourcePage { try store.listResources(limit: limit, after: after) }
    func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot> { try store.commitResource(request) }
    func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? { try store.resolveResource(reference) }
}

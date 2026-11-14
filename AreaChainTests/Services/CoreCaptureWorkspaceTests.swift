import ApplicationCore
import CoreContracts
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureWorkspaceTests {
    @Test func completeCommandsFreezeCaptureAndMetadataThenPublishAndRevealTheFixedResource() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), provider = scene.provider()
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: provider, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init())
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        let source = "/capture display 1"
        fixture.task.session.commandBuffer.text = source
        #expect(!workspace.submit(source))
        await capture.work?.value
        let batch = try #require(capture.session.current)
        #expect(batch.request.target == scene.targets[0] && capture.session.state == .captured)
        let command = "/capture save --name \"Original capture name\" --notes \"Frozen notes\""
        fixture.task.session.commandBuffer.text = command
        #expect(!workspace.submit(command))
        capture.name = "Later input"; capture.notes = "Later notes"
        fixture.task.session.commandBuffer.text = "later command"
        await capture.work?.value; await workspace.resourcePreviewWork?.value
        let stored = try fixture.task.store.listResources(limit: 10, after: nil)
        let value = try #require(stored.items.first)
        let calls = await provider.captureCount
        #expect(stored.items.count == 1 && calls == 1 && value.metadata.name == "Original capture name" && value.metadata.notes == "Frozen notes")
        #expect(capture.name == "Later input" && capture.notes == "Later notes" && fixture.task.session.commandBuffer.text == "later command")
        #expect(capture.messageKey == "capture.saved" && capture.prepareToClose())
        #expect(workspace.resourcePreview?.reference == .fixed(value.content.reference))
        guard case .image(let image) = workspace.resourcePreview?.visual else { Issue.record("fixed capture preview did not decode"); return }
        #expect(image.width == 800 && image.height == 450)
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(resources.items.count == 1)
        fixture.task.session.commandBuffer.text = "/capture list"
        #expect(!workspace.submit("/capture list"))
        await capture.work?.value
        #expect(fixture.task.session.commandBuffer.text.isEmpty && capture.journals.count == 1)
    }

    @Test func discardDoesNotCreateAResourceAndFreshControllerDiscoversDurableSaves() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), provider = scene.provider()
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: provider, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init())
        try capture.capture(scene.targets[2]); await capture.work?.value
        let first = try #require(capture.session.current)
        #expect(!capture.prepareToClose())
        try capture.discard(first.request.id)
        #expect(capture.prepareToClose())
        let empty = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(empty.items.isEmpty)
        try capture.capture(scene.targets[2]); await capture.work?.value
        let second = try #require(capture.session.current)
        #expect(second.request.id != first.request.id)
        try capture.save(second.request.id, name: "Durable capture"); await capture.work?.value
        let restored = CoreCaptureWorkspace(session: CoreCaptureSession(provider: provider, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init())
        try restored.reload(); await restored.work?.value
        let journal = try #require(restored.journals.first)
        #expect(restored.session.captures.isEmpty)
        try restored.recover(journal.reference, retry: true); await restored.work?.value
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        let calls = await provider.captureCount
        #expect(resources.items.count == 1 && calls == 2 && restored.messageKey == "capture.saved")
    }
}

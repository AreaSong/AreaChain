import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureImageIntegrationTests {
    @Test func injectedPlatformRegionPublishesThroughSharedSchemaThenEditsAndRecoversWithoutRecapturing() async throws {
        let capture = try PlatformActionFixture(); defer { capture.close() }
        let fixture = capture.fixture
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: fixture.task.store))
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.task.store,
            resources: fixture.resources, capture: capture.capture, imageEdits: images)
        defer { workspace.cancelSearchBeforeStoreClose() }
        func command(_ text: String) -> Bool { fixture.task.session.commandDraft = text; return fixture.task.session.submitCommand() }
        #expect(!command("/capture platform-sources")); await capture.capture.work?.value
        #expect(!command("/capture region -3,-3,2,3 --source platform")); await capture.capture.work?.value
        let syntheticCalls = await capture.synthetic.captureCount
        #expect(capture.backend.captures.count == 1 && syntheticCalls == 0)
        #expect(!command("/capture save --name \"Captured for edit\""))
        await capture.capture.work?.value; await workspace.resourcePreviewWork?.value
        let captured = try fixture.task.store.readResourceTarget(.name("Captured for edit"))
        #expect(captured.content.capture?.mode == .region)
        #expect(captured.content.capture?.pixelWidth == 2 && captured.content.capture?.pixelHeight == 3)
        guard case .image(let image) = workspace.resourcePreview?.visual else { Issue.record("Expected actual fixed PNG preview"); return }
        #expect(image.width == 2 && image.height == 3)
        #expect(!command("/image open \"Captured for edit\"")); await images.work?.value; await workspace.resourcePreviewWork?.value
        #expect(command("/image rotate")); #expect(command("/image crop --rect 0,0,2,2"))
        #expect(!command("/image save")); await images.work?.value
        #expect(images.messageKey == "image.edit.saved")
        let currentValue = try fixture.task.store.readResource(captured.metadata.reference.object)
        let current = try #require(currentValue)
        #expect(current.content.reference != captured.content.reference && current.content.capture == nil)
        let origin = try fixture.task.store.readImageEditOutput(current.content.reference)
        #expect(origin?.input.definition.source == captured.content.reference)
        #expect(!command("/image save-copy --name \"Independent edited capture\"")); await images.work?.value
        let copy = try fixture.task.store.readResourceTarget(.name("Independent edited capture"))
        #expect(copy.metadata.reference.object != captured.metadata.reference.object)
        let flushed = await images.flushDrafts(); #expect(flushed)
        let capturePage = try fixture.task.store.listCapturedImports(limit: 10, after: nil)
        let captureJournal = try #require(capturePage.items.first)
        let imagePage = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        #expect(capturePage.items.count == 1 && imagePage.items.count == 2)
        workspace.cancelSearchBeforeStoreClose(); try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let original = try reopened.openResource(.fixed(captured.content.reference))
        #expect(original.content == captured.content && original.content.capture?.mode == .region)
        let restoredCapture = CoreCapturedResourceBridge(port: reopened, library: fixture.task.library)
        _ = try await restoredCapture.publish(captureJournal.reference)
        let restoredImages = CoreImageEditPublication(port: reopened)
        for item in imagePage.items {
            _ = try await restoredImages.publish(item.reference, retry: true)
            _ = try await restoredImages.publish(item.reference, retry: true)
        }
        let preserved = try reopened.readResource(captured.metadata.reference.object)
        let all = try reopened.listResources(limit: 10, after: nil)
        #expect(preserved == current && all.items.count == 2 && capture.backend.captures.count == 1)
        let stillOriginal = try reopened.openResource(.fixed(captured.content.reference))
        #expect(stillOriginal.bytes == original.bytes && stillOriginal.content == original.content)
    }
}

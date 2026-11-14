import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureOwnWindowCommandTests {
    @Test func explicitOwnWindowCommandUsesOnlyTheInjectedSourceAndSavingNeverInvokesItAgain() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), ordinary = scene.provider(), owned = scene.provider(), count = CaptureOwnWindowCount()
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: ordinary, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init(),
            ownWindowSource: { token in
                count.prepares += 1; try token.check()
                return .init(target: .window(scene.window), provider: owned, finish: {
                    count.finishes += 1; return .init(candidateClosed: true, finishCount: 1)
                })
            })
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        #expect(count.prepares == 0)
        #expect(!workspace.submit("/capture list")); await capture.work?.value
        #expect(count.prepares == 0)
        fixture.task.session.commandBuffer.text = "/capture own-window"
        #expect(!workspace.submit("/capture own-window")); await capture.work?.value
        let first = try #require(capture.session.current)
        #expect(first.request.target == .window(scene.window) && count.prepares == 1 && count.finishes == 1)
        #expect(fixture.task.session.commandBuffer.text.isEmpty)
        #expect(!workspace.submit("/capture save --name \"Own canvas\"")); await capture.work?.value
        let journal = try #require(capture.journals.first)
        #expect(!workspace.invokeCapture(.retry, input: .init(request: journal.reference))); await capture.work?.value
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        let ordinaryCalls = await ordinary.captureCount, ownedCalls = await owned.captureCount
        #expect(resources.items.count == 1 && count.prepares == 1 && count.finishes == 1 && ordinaryCalls == 0 && ownedCalls == 1)
        #expect(!workspace.submit("/capture own-window")); await capture.work?.value
        #expect(capture.session.current?.request.id != first.request.id && count.prepares == 2 && count.finishes == 2)
    }

    @Test func cancelBeforeTargetIsReadyRejectsTheLateSourceAndPreservesNoCapture() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), ordinary = scene.provider(), owned = scene.provider(), barrier = CoreSearchBarrier()
        let count = CaptureOwnWindowCount()
        defer { barrier.release() }
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: ordinary, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init(),
            ownWindowSource: { _ in
                await Task.detached { barrier.pause() }.value
                return .init(target: .window(scene.window), provider: owned, finish: {
                    count.finishes += 1; return .init(candidateClosed: true, finishCount: 1)
                })
            })
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        #expect(!workspace.submit("/capture own-window")); try await barrier.wait()
        let identity = try #require(capture.cancelIdentity)
        #expect(workspace.invokeCapture(.cancel, input: .init(capture: identity)))
        barrier.release(); await capture.work?.value
        let ordinaryCalls = await ordinary.captureCount, ownedCalls = await owned.captureCount
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(capture.session.captures.isEmpty && resources.items.isEmpty && ordinaryCalls == 0 && ownedCalls == 0)
        #expect(capture.messageKey == "capture.cancelled" && capture.prepareToClose() && count.finishes == 1)
    }

    @Test func missingOwnedTargetDoesNotFallBackToTheOrdinarySyntheticDirectory() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), ordinary = scene.provider()
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: ordinary, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init(),
            ownWindowSource: { _ in throw CoreCaptureError.targetUnavailable })
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        #expect(!workspace.submit("/capture own-window")); await capture.work?.value
        let calls = await ordinary.captureCount
        #expect(calls == 0 && capture.session.current == nil && capture.messageKey == "capture.failed")
    }
}

@MainActor private final class CaptureOwnWindowCount {
    var prepares = 0
    var finishes = 0
}

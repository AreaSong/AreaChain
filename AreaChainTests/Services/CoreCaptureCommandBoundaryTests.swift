import ApplicationCore
import CoreContracts
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureCommandBoundaryTests {
    @Test(arguments: [
        "/capture region \"0,0,bad,100,100\"",
        "/capture region \"0,0,,100,100\"",
        "/capture region \"0,,100,100\"",
        "/capture region \",0,100,100\"",
        "/capture region \"0,0,100,\"",
        "/capture region \"0,0,100\"",
        "/capture region \"0,0,100,100,1\"",
        "/capture region \"\"",
        "/capture region",
        "/capture region \"nan,0,100,100\"",
        "/capture region \"0,-inf,100,100\"",
        "/capture region \"0,0,Infinity,100\"",
        "/capture region \"1e309,0,100,100\""
    ])
    func malformedRegionCommandNeverCapturesPublishesOrConsumesTheInput(command: String) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), provider = scene.provider()
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: provider, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init())
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        fixture.task.session.commandBuffer.text = command
        #expect(!workspace.submit(command))
        await capture.work?.value; await capture.session.work?.value
        let calls = await provider.captureCount
        #expect(calls == 0)
        #expect(capture.session.current == nil && capture.session.captures.isEmpty)
        #expect(fixture.task.session.commandBuffer.text.utf8.elementsEqual(command.utf8))
        let resources = try fixture.task.store.listResources(limit: 20, after: nil)
        let prepared = try fixture.task.store.listCapturedImports(limit: 20, after: nil)
        #expect(resources.items.isEmpty && prepared.items.isEmpty)
    }

    @Test func fourValidComponentsKeepNegativeCoordinatesAndTheExactFrozenRegionTarget() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), provider = scene.provider()
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: provider, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init())
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        let command = "/capture region \"-700,-50,100,100\""
        fixture.task.session.commandBuffer.text = command
        #expect(!workspace.submit(command))
        await capture.work?.value; await capture.session.work?.value
        let calls = await provider.captureCount, result = try #require(capture.session.current)
        #expect(calls == 1 && capture.session.state == .captured)
        guard case .region(let bounds, let surfaces) = result.request.target else {
            Issue.record("合法区域命令必须冻结region而非改拍display/window"); return
        }
        #expect(bounds.origin.x == -700 && bounds.origin.y == -50 && bounds.width == 100 && bounds.height == 100)
        #expect(surfaces == scene.displays)
        #expect(fixture.task.session.commandBuffer.text.isEmpty)
        let resources = try fixture.task.store.listResources(limit: 20, after: nil)
        let prepared = try fixture.task.store.listCapturedImports(limit: 20, after: nil)
        #expect(resources.items.isEmpty && prepared.items.isEmpty)
    }
}

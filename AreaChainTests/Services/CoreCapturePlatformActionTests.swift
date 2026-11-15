import ApplicationCore
import CoreGraphics
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCapturePlatformActionTests {
    @Test func explicitPlatformCommandsDoNotChangeTheSyntheticDefaultAndSaveReplaysOnlyOriginalBytes() async throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        #expect(fixture.backend.reads == 0 && fixture.backend.captures.isEmpty)
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        #expect(fixture.backend.reads == 1 && fixture.backend.captures.isEmpty)
        #expect(!fixture.command("/capture display 1")); await fixture.capture.work?.value
        let synthetic = try #require(fixture.capture.session.current)
        #expect(synthetic.request.origin == .synthetic && synthetic.frames[0].image.width == 800)
        try fixture.capture.discard(synthetic.request.id)
        #expect(!fixture.command("/capture display 1 --source platform")); await fixture.capture.work?.value
        let platform = try #require(fixture.capture.session.current)
        let ordinaryCalls = await fixture.synthetic.captureCount
        #expect(platform.request.origin == .platform && platform.frames[0].image.width == 8 && ordinaryCalls == 1)
        #expect(fixture.backend.captures.count == 1)
        #expect(!fixture.command("/capture save --name \"Platform mock PNG\"")); await fixture.capture.work?.value
        let journal = try #require(fixture.capture.journals.first)
        #expect(!fixture.workspace.invokeCapture(.retry, input: .init(request: journal.reference))); await fixture.capture.work?.value
        let stored = try fixture.fixture.task.store.listResources(limit: 10, after: nil)
        #expect(stored.items.count == 1 && stored.items[0].content.capture?.pixelWidth == 8 && fixture.backend.captures.count == 1)
    }

    @Test func stalePlatformButtonPermissionFailureAndUnknownSourceNeverFallBack() async throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        let old = try #require(fixture.capture.platformSnapshot), target = try #require(old.surfaces.first)
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        #expect(!fixture.workspace.invokeCapture(.display, input: .init(target: .display(target), origin: .platform,
            directoryGeneration: old.generation)))
        #expect(fixture.backend.captures.isEmpty)
        #expect(!fixture.command("/capture display 1 --source typo"))
        fixture.backend.granted = false
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        #expect(fixture.capture.platformSnapshot == nil && fixture.capture.messageKey == "capture.permissionRequired")
        #expect(!fixture.command("/capture display 1 --source platform")); await fixture.capture.work?.value
        let calls = await fixture.synthetic.captureCount
        #expect(fixture.backend.captures.isEmpty && calls == 0 && fixture.capture.session.current == nil)
        #expect(fixture.fixture.task.session.commandBuffer.text == "/capture display 1 --source platform")
    }

    @Test func platformRegionButtonAndCommandUseOneStrictParserAndOriginalDisplayPixelCoordinates() async throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        let snapshot = try #require(fixture.capture.platformSnapshot)
        #expect(!fixture.workspace.invokeCapture(.region, input: .init(regionText: "-3,-3,bad,2,2", origin: .platform,
            directoryGeneration: snapshot.generation)))
        #expect(fixture.backend.captures.isEmpty)
        #expect(!fixture.workspace.invokeCapture(.region, input: .init(regionText: "-3,-3,2,2", origin: .platform,
            directoryGeneration: snapshot.generation)))
        await fixture.capture.work?.value
        let result = try #require(fixture.capture.session.current)
        #expect(result.request.origin == .platform && result.frames.count == 1)
        #expect(result.frames[0].image.width == 2 && result.frames[0].pieces[0].sourceRect == CGRect(x: 1, y: 1, width: 2, height: 2))
        #expect(fixture.backend.captures.first?.localSourceRect == CGRect(x: 1, y: 1, width: 2, height: 2))
    }
}

@MainActor final class PlatformActionFixture {
    let fixture: CoreResourceWorkspaceFixture
    let backend: PlatformActionBackend
    let synthetic: CoreSyntheticCaptureProvider
    let capture: CoreCaptureWorkspace
    let workspace: CoreWorkspaceSession
    init() throws {
        fixture = try CoreResourceWorkspaceFixture(); backend = try PlatformActionBackend()
        let scene = CoreSyntheticCaptureScene(); synthetic = scene.provider()
        capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: synthetic, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets,
            policy: .init(), platformDirectory: CoreSCKCaptureDirectory(backend: backend))
        workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
    }
    func command(_ text: String) -> Bool { fixture.task.session.commandBuffer.text = text; return workspace.submit(text) }
    func close() { fixture.close() }
}

@MainActor final class PlatformActionBackend: CoreSCKCaptureBackend {
    var granted = true
    var reads = 0
    var captures: [CoreSCKFrameRequest] = []
    var windows: [CoreSCKWindowFact] = []
    let image: CGImage
    init() throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        image = try #require(context.makeImage())
    }
    func permissionGranted() -> Bool { granted }
    func readSources() async throws -> CoreSCKDirectoryFacts {
        reads += 1
        return .init(displays: [.init(id: 1, bounds: .init(x: -4, y: -4, width: 8, height: 8), pixelWidth: 8, pixelHeight: 8)], windows: windows)
    }
    func capture(_ request: CoreSCKFrameRequest, limits: CoreCaptureLimits, cancellation: CoreCaptureCancellation) async throws -> CGImage {
        captures.append(request)
        if case .window = request { return image }
        guard let crop = request.localSourceRect else { throw CoreCaptureError.invalidTarget }
        return try #require(image.cropping(to: crop))
    }
}

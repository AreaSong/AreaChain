import AppKit
import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import ImageIO
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryWorkspaceCaptureTests {
    @Test func syntheticThreeModesPublishOnlyOnSaveAndKeepFixedReferences() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let session = OrdinaryLibraryWorkspaceSession(slot: fixture.slot, captureSource: .init())
        let workspace = try await Self.open(session, create: true)
        let capture = try #require(workspace.capture), resources = try #require(workspace.resources)
        #expect(capture.hasSyntheticSource && !capture.hasPlatformDirectory && !capture.hasOwnWindowSource)
        try verifyUnavailableSources(workspace, capture: capture)
        let commands = [("/capture display 1", "Display"), ("/截图 窗口 500", "Window"),
                        ("/capture region --rect -800,-100,1620,450", "Region")]
        for (operation, name) in commands {
            let previous = resources.items.count
            #expect(!Self.submit(operation, workspace)); await capture.work?.value
            #expect(capture.session.current?.request.origin == .synthetic && resources.items.count == previous)
            #expect(!Self.submit("/capture save --name " + name, workspace)); await capture.work?.value
            await workspace.resourcePreviewWork?.value
            #expect(resources.items.count == previous + 1 && capture.messageKey == "capture.saved")
            #expect(workspace.tasks.commandDraft.isEmpty)
        }
        let display = try resources.readTarget(.name("Display")), window = try resources.readTarget(.name("Window"))
        let region = try resources.readTarget(.name("Region"))
        let displayCapture = try #require(display.content.capture), windowCapture = try #require(window.content.capture)
        #expect(displayCapture.mode == .display && displayCapture.pixelWidth == 800 && displayCapture.pieces.first?.source.nativeID == 1)
        #expect(windowCapture.mode == .window && windowCapture.pixelHeight == 450 && windowCapture.pieces.first?.source.nativeID == 500)
        try await verifyRegion(region, resources: resources)
        #expect(workspace.resourcePreview?.reference == .fixed(region.content.reference))
        try #require(Self.submit("/record create --title SourceRef", workspace))
        let version = region.content.reference.contentRevision.rawValue
        let linked = "/content reference-add SourceRef --owner record --to Region --to-owner resource --version \(version)"
        try #require(Self.submit(linked, workspace))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        let recovered = try await Self.open(session, create: false)
        let record = try recovered.records.readTarget(.name("SourceRef"))
        #expect(record.document.relations.map(\.target) == [.fixed(region.content.reference)])
        let reopenedCapture = try #require(recovered.capture)
        #expect(reopenedCapture.session.captures.isEmpty)
        let reopenedResources = try #require(recovered.resources)
        let stored = try reopenedResources.readTarget(.reference(region.metadata.reference.object))
        #expect(stored == region)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
    }

    @Test(arguments: [true, false])
    func lostWriteReplyRecoversTheOriginalRequestWithoutRecreatingTheSource(lostPreparation: Bool) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let noSource = OrdinaryLibraryWorkspaceSession(slot: fixture.slot)
        let empty = try await Self.open(noSource, create: true)
        #expect(empty.capture == nil && empty.registry.action(for: "capture.list") == nil)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: noSource))

        var writes: [CoreCaptureWriteStage] = []
        let source = OrdinarySyntheticCaptureSource(observeWrite: { stage in
            writes.append(stage)
            switch (lostPreparation, stage) {
            case (true, .preparation), (false, .publication): throw CoreCaptureError.uncertainPublication
            default: return
            }
        })
        let host = OrdinaryLibraryWorkspaceSession(slot: fixture.slot, captureSource: source)
        let workspace = try await Self.open(host, create: false)
        let capture = try #require(workspace.capture), resources = try #require(workspace.resources)
        #expect(!Self.submit("/capture window 500", workspace)); await capture.work?.value
        let original = try #require(capture.session.current)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host) && host.workspace === workspace)
        #expect(!Self.submit("/capture save --name Frozen", workspace)); await capture.work?.value
        #expect(capture.messageKey == "capture.uncertain" && workspace.tasks.commandDraft == "/capture save --name Frozen")
        if lostPreparation {
            #expect(!capture.prepareToClose() && !capture.canDiscard(original.request.id))
        } else {
            #expect(capture.prepareToClose())
            #expect(!Self.submit("/resource update Frozen --name Later", workspace)); await workspace.resourceWork?.value
            let updated = try resources.readTarget(.name("Later"))
            #expect(updated.metadata.name == "Later")
        }
        #expect(!Self.submit("/capture list", workspace)); await capture.work?.value
        let durable = try #require(capture.journals.first)
        #expect(capture.prepareToClose() && capture.session.current?.request == original.request)
        #expect((durable.publication == nil) == lostPreparation)
        guard case .create(let frozen) = durable.request.mutation else { throw CoreCaptureError.invalidResult }
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))

        let recovered = try await Self.open(noSource, create: false), recovery = try #require(recovered.capture)
        #expect(!recovery.canSample && recovery.session.captures.isEmpty && recovered.library == workspace.library)
        #expect(recovered.registry.action(for: "capture.display") == nil && recovered.registry.action(for: "capture.save") == nil)
        #expect(!Self.submit("/capture list", recovered)); await recovery.work?.value
        #expect(recovery.journals == [durable])
        let command = Self.requestCommand(durable.reference, retry: lostPreparation)
        #expect(!Self.submit(command, recovered))
        recovered.tasks.commandDraft = "Keep the later input"
        await recovery.work?.value
        await recovered.resourcePreviewWork?.value
        let reopenedResources = try #require(recovered.resources)
        let current = try reopenedResources.readTarget(.reference(frozen.metadata.reference.object))
        #expect(current.metadata.name == (lostPreparation ? "Frozen" : "Later"))
        #expect(recovery.journals.first?.request == durable.request && recovery.journals.first?.publication != nil)
        #expect(recovered.resourcePreview == nil)
        #expect(recovered.resources?.items.count == 1 && recovered.tasks.commandDraft == "Keep the later input")
        #expect(writes.count == (lostPreparation ? 1 : 2) && recovery.session.captures.isEmpty)
        let reference = frozen.content.reference
        let open = "/resource open id:\(reference.object.library.rawValue)/\(reference.object.object.rawValue)"
            + " --version \(reference.contentRevision.rawValue)"
        #expect(!Self.submit(open, recovered)); await recovered.resourcePreviewWork?.value
        let preview = try #require(recovered.resourcePreview)
        #expect(preview.reference == .fixed(reference) && preview.read?.bytes?.isEmpty == false)
        #expect(preview.read?.content.digest == frozen.content.digest && recovered.tasks.commandDraft.isEmpty)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: noSource))
    }

    @Test func reentrantFeedbackAndRetainedActionsCannotCloseOrMutateAReplacementWorkspace() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let session = OrdinaryLibraryWorkspaceSession(slot: fixture.slot, captureSource: .init())
        let first = try await Self.open(session, create: true), capture = try #require(first.capture)
        let oldTarget = try #require(capture.targets.first)
        let oldAction = try #require(first.registry.action(for: "capture.display") as? CoreCaptureAction)
        let existing = capture.onFeedback
        var refused = false
        capture.onFeedback = { key in
            if key == "capture.processing", !refused {
                refused = !session.execute(.close, command: nil).success
            }
            existing?(key)
        }
        try capture.reload(); await capture.work?.value
        #expect(refused && session.workspace === first)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        #expect(capture.isRetired)
        let fresh = try await Self.open(session, create: false), current = try #require(fresh.capture)
        let later = "Unsubmitted newer input"
        fresh.tasks.commandDraft = later
        #expect(!oldAction.invoke(.init(target: oldTarget)).success && fresh.tasks.commandDraft == later)
        #expect(throws: CoreCaptureError.unavailable) { try capture.reload() }
        await #expect(throws: CoreCaptureError.unavailable) { _ = try await capture.bridge.page() }
        #expect(throws: CoreCaptureError.unavailable) { try capture.session.capture(target: oldTarget, policy: .init()) }
        #expect(!fresh.invokeCapture(.display, input: .init(target: oldTarget))); await current.work?.value
        #expect(current.session.state == .failed(.targetChanged) && current.session.captures.isEmpty)
        #expect(fresh.tasks.commandDraft == later && fresh.resources?.items.isEmpty == true)
        #expect(!Self.submit("/capture display 1", fresh)); await current.work?.value
        let sample = try #require(current.session.current)
        #expect(Self.submit("/capture discard \(sample.request.id)", fresh))
        #expect(current.prepareToClose())
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
    }

    private func verifyUnavailableSources(_ workspace: CoreWorkspaceSession, capture: CoreCaptureWorkspace) throws {
        #expect(workspace.registry.action(for: "capture.own-window") == nil)
        #expect(workspace.registry.action(for: "capture.platform-sources") == nil)
        for invalid in ["/capture display 1 --source platform", "/capture window 500 --source platform",
                        "/capture region --rect -800,-100,1620,450 --source platform", "/capture display 1 --source invented",
                        "/capture platform-sources", "/capture own-window"] {
            #expect(!Self.submit(invalid, workspace) && workspace.tasks.commandDraft == invalid)
        }
        #expect(capture.work == nil && capture.session.work == nil && capture.session.captures.isEmpty && capture.platformSnapshot == nil)
        #expect(workspace.resources?.items.isEmpty == true)
    }

    private func verifyRegion(_ value: ResourceSnapshot, resources: CoreResourceSession) async throws {
        let source = try #require(value.content.capture)
        #expect(source.mode == .region && source.pixelWidth == 3240 && source.pixelHeight == 900)
        #expect(source.outputPixelsPerPoint == 2 && source.pieces.map(\.sourceScaleX) == [1, 2])
        let read = try await resources.openContent(.fixed(value.content.reference))
        let bytes = try #require(read.bytes)
        let decoder = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
        #expect(image.width == 3240 && image.height == 900)
        let left = try alpha(image, x: 100), gap = try alpha(image, x: 1620), right = try alpha(image, x: 1800)
        #expect(left == 255 && gap == 0 && right == 255)
    }

    private func alpha(_ image: CGImage, x: Int) throws -> UInt8 {
        let sample = try #require(image.cropping(to: .init(x: x, y: 12, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: .init(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel[3]
    }

    static func open(_ session: OrdinaryLibraryWorkspaceSession, create: Bool) async throws -> CoreWorkspaceSession {
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(create ? "/library create" : "/library open", in: session))
        await session.work?.value
        return try #require(session.workspace)
    }

    @discardableResult static func submit(_ source: String, _ workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = source
        return workspace.submit(source)
    }

    private static func requestCommand(_ reference: CommitRequestRef, retry: Bool) -> String {
        "/capture \(retry ? "retry" : "resolve") \(reference.request.rawValue) --invocation \(reference.invocation.rawValue)"
    }
}

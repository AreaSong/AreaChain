import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreResourceImageViewingTests {
    @Test func actualPixelsStayFixedAndViewCommandsDoNotPublishOrEditTheResource() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let source = try await f.importFile(try f.file("wide.png", png(width: 3000, height: 2)), name: "Wide")
        _ = f.workspace.invokeResource(.open, input: .init(target: source.metadata.reference.object))
        await f.workspace.resourcePreviewWork?.value; await f.workspace.imageViewer.work?.value
        let viewer = f.workspace.imageViewer
        guard case .image(let thumb) = f.workspace.resourcePreview?.visual else { Issue.record("Missing actual image"); return }
        #expect(thumb.width == 2048 && viewer.image?.width == 3000 && viewer.source == source.content.reference)
        try viewer.updateViewport(size: .init(width: 1000, height: 500), backingScale: 2)
        #expect(f.command("/viewer actual"))
        #expect(viewer.geometry?.scale == 0.5 && viewer.geometry?.backingPixelsPerImagePixel == 1)
        #expect(f.command("/viewer zoom 2")); #expect(f.command("/viewer pan --x 10 --y 5")); #expect(f.command("/viewer rotate"))
        #expect(viewer.geometry?.quarterTurns == 1)
        #expect(f.command("/viewer fit")); #expect(viewer.geometry?.mode == .fit)
        let original = try f.task.store.readResource(source.metadata.reference.object)
        let drafts = try f.task.store.listImageEditDrafts(limit: 10, after: nil)
        #expect(original == source && drafts.items.isEmpty && f.workspace.imageEdits == nil)
        let replacement = try f.file("small.png", f.image())
        #expect(!f.command("/resource update \"Wide\" --source \"\(replacement.path)\""))
        await f.workspace.resourceWork?.value
        #expect(viewer.source == source.content.reference && viewer.image?.width == 3000)
        let fixed = try f.task.store.openResource(.fixed(source.content.reference))
        #expect(fixed.content == source.content && fixed.bytes != nil)
    }

    @Test func lateFixedReadAndOldCanvasCallbackCannotReplaceNewPreviewOrReopenAfterClose() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let first = try await f.importFile(try f.file("first.png", png(width: 3000, height: 2)), name: "First")
        let second = try await f.importFile(try f.file("second.png", f.image()), name: "Second")
        let held = f.resourcePort.holdVersion(first.content.reference)
        _ = f.workspace.invokeResource(.open, input: .init(target: first.metadata.reference.object))
        await f.workspace.resourcePreviewWork?.value
        let oldWork = f.workspace.imageViewer.work
        let oldPresentation = try #require(f.workspace.resourcePreview)
        try await held.wait()
        _ = f.workspace.invokeResource(.open, input: .init(target: second.metadata.reference.object))
        await f.workspace.resourcePreviewWork?.value; await f.workspace.imageViewer.work?.value
        held.release(); await oldWork?.value
        let current = try #require(f.workspace.resourcePreview)
        #expect(f.workspace.imageViewer.source == second.content.reference && f.workspace.imageViewer.image?.width == 8)
        #expect(!f.workspace.invokeImageView(.rotate, input: .init(previewID: oldPresentation.id, source: first.content.reference)))
        #expect(f.workspace.resourcePreview?.id == current.id && f.workspace.imageViewer.geometry?.quarterTurns == 0)
        f.workspace.dismissPreview()
        #expect(f.workspace.imageViewer.image == nil && f.workspace.imageViewer.work == nil)
    }

    @Test func resourceAndSearchGalleriesUseTheirRealPageCursorsAndRejectRefreshedSources() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let bytes = try f.image()
        for index in 0..<101 { try seed(f, index: index, bytes: bytes) }
        #expect(f.resources.refresh()); #expect(f.resources.items.count == 100 && f.resources.next != nil)
        let last = try #require(f.resources.items.last)
        _ = f.workspace.invokeResource(.open, input: .init(reference: .fixed(last.content.reference),
            imageGallery: f.workspace.resourceListImageGallery()))
        await f.workspace.resourcePreviewWork?.value; await f.workspace.imageViewer.work?.value
        #expect(!f.command("/viewer next"))
        await f.workspace.imageNavigationWork?.value; await f.workspace.resourcePreviewWork?.value; await f.workspace.imageViewer.work?.value
        #expect(f.workspace.imageViewer.gallery?.references.count == 101)
        let selected = f.workspace.imageViewer.source
        #expect(selected != last.content.reference)
        #expect(f.resources.refresh()); #expect(!f.command("/viewer previous"))
        await f.workspace.imageNavigationWork?.value
        #expect(f.workspace.imageViewer.source == selected && f.workspace.imageViewer.messageKey == "image.viewer.galleryUnavailable")
        #expect(f.workspace.invokeSearch(.query, input: .init(text: "Gallery")))
        await f.workspace.search?.pendingOperation?.value
        let search = try #require(f.workspace.search), hit = try #require(search.items.last)
        #expect(search.items.count == 50 && search.next != nil)
        #expect(f.workspace.invokeSearch(.open, input: .init(object: hit.object.object, source: search.source)))
        await search.pendingOperation?.value; await f.workspace.resourcePreviewWork?.value; await f.workspace.imageViewer.work?.value
        #expect(!f.command("/viewer next"))
        await f.workspace.imageNavigationWork?.value; await f.workspace.resourcePreviewWork?.value; await f.workspace.imageViewer.work?.value
        #expect(f.workspace.imageViewer.gallery?.references.count == 100)
        #expect(f.workspace.imageViewer.source != hit.resourceVersion && f.workspace.previewSearchQuery?.text == "Gallery")
        #expect(f.command("/content close")); #expect(f.task.session.commandDraft == "Gallery" && search.isPresented)
    }

    @Test func viewingAndGalleryNavigationPreserveAnExistingDirtyImageDraft() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let first = try await f.importFile(try f.file("a.png", f.image()), name: "A")
        let second = try await f.importFile(try f.file("b.png", f.image()), name: "B")
        let images = CoreImageEditSession(resources: f.task.store, library: f.task.library, commandBuffer: f.task.session.commandBuffer)
        let workspace = CoreWorkspaceSession(tasks: f.task.session, records: f.records, objects: f.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: f.resources, imageEdits: images)
        defer { workspace.dismissPreview() }
        try images.open(first.content.reference); await images.work?.value
        await workspace.resourcePreviewWork?.value; await workspace.imageViewer.work?.value
        try images.append(.rotateClockwise90)
        let draft = try #require(images.activeDraft), body = try draft.body()
        let gallery = workspace.resourceListImageGallery()
        workspace.startResourcePreview(.fixed(first.content.reference), imageGallery: gallery, viewingOnly: true)
        await workspace.resourcePreviewWork?.value; await workspace.imageViewer.work?.value
        #expect(workspace.invokeImageView(.rotate))
        let index = try #require(gallery.references.firstIndex(of: first.content.reference))
        _ = workspace.invokeImageView(index == 0 ? .next : .previous)
        await workspace.imageNavigationWork?.value; await workspace.resourcePreviewWork?.value; await workspace.imageViewer.work?.value
        #expect(workspace.imageViewer.source == second.content.reference)
        let after = try draft.body()
        #expect(images.activeDraft === draft && after == body && draft.isDirty)
        let unchangedFirst = try f.task.store.readResource(first.metadata.reference.object)
        let unchangedSecond = try f.task.store.readResource(second.metadata.reference.object)
        #expect(unchangedFirst == first && unchangedSecond == second)
    }

    private func seed(_ f: CoreResourceWorkspaceFixture, index: Int, bytes: Data) throws {
        let id = try #require(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1)))
        let object = ObjectRef(library: f.task.library, object: .init(rawValue: id))
        let request = CommitRequestRef(library: f.task.library, invocation: .fresh(), request: .fresh())
        let content = try f.task.store.stageResource(.init(request: request,
            version: .init(object: object, contentRevision: .fresh()), filename: "gallery.png", mediaType: "image/png", data: bytes))
        let instant = try Instant(Date(timeIntervalSince1970: 1000))
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()),
            name: "Gallery \(index)", createdAt: instant, modifiedAt: instant)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        guard case .committed = try f.task.store.commitResource(.init(reference: request, mutation: .create(snapshot))) else {
            throw CoreResourceFailure.rejected
        }
    }
    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(.init(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage()), data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination)); return data as Data
    }
}

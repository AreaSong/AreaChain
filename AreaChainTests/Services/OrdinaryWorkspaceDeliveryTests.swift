import AppKit
import ApplicationCore
import CoreContracts
import Domain
import ImageIO
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryWorkspaceDeliveryTests {
    @Test func fixedOriginalEditorResultAndBothSavedTablesUseOneDeliverySession() async throws {
        let f = try OrdinaryWorkspaceDeliveryFixture()
        defer { f.close() }
        let host = try f.base.candidate(deliveryTargets: f.targets)
        let workspace = try await f.base.open(host, create: true)
        let source = try await f.base.retainOCRImage(in: workspace)
        let delivery = try #require(workspace.resourceDelivery)
        try await f.verifyOriginal(source.version, bytes: source.bytes, in: workspace)
        try await f.openAndCrop(source.version, in: workspace)
        let png = try await f.deliver("/image export-result --name cropped.png", in: workspace)
        let jpeg = try await f.deliver("/image export-result --format jpeg --quality 0.8 --background 255,255,255 --name cropped.jpg", in: workspace)
        try f.verifyPixels("cropped.png", width: 1400, height: 800, media: png.mediaType)
        try f.verifyPixels("cropped.jpg", width: 1400, height: 800, media: jpeg.mediaType)
        #expect(png.status == .delivered && jpeg.status == .delivered && jpeg.encoding != nil)
        let current = try workspace.resources?.readTarget(.reference(source.version.object))
        #expect(current?.content.reference == source.version)
        #expect(workspace.imageEdits?.savedItems.isEmpty == true)
        for owner in ["task", "record"] {
            let saved = try f.saveTable(owner: owner, in: workspace)
            let exported = try await f.deliver("/content table-export Owner --owner \(owner) --table-index 1 --name \(owner).csv", in: workspace)
            let block = try #require(CoreDocumentOperations.tableBlocks(in: saved).first)
            let table = try CoreDocumentOperations.table(block.id, in: saved)
            #expect(exported.status == .delivered && exported.tableSource?.version == saved.version)
            let bytes = try f.bytes(owner + ".csv")
            #expect(try DocumentTableCSV.decode(bytes) == f.rows)
            #expect(try DocumentTableCSV.encode(table) == bytes)
            #expect(bytes == f.expectedCSV)
        }
        #expect(workspace.resourceDelivery === delivery && delivery.items.count == 7)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func lostReplyAndCollisionGuardClosePreserveExternalContentsAndRetireOldOperations() async throws {
        let f = try OrdinaryWorkspaceDeliveryFixture()
        defer { f.close() }
        var writes = 0, drop = true
        var targets = f.targets
        targets.confirmWrite = { _ in writes += 1; return !drop }
        let host = try f.base.candidate(deliveryTargets: targets)
        let first = try await f.base.open(host, create: true)
        let image = try await f.base.retainOCRImage(in: first)
        let delivery = try #require(first.resourceDelivery)
        let action = try #require(first.registry.action(for: "delivery.retry") as? CoreResourceDeliveryAction)
        let csvAction = try #require(first.registry.action(for: "content.table-export") as? CoreDocumentTableExportAction)
        let record = try f.saveTable(owner: "record", in: first)
        let source = f.originalCommand(image.version, output: "uncertain.png")
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(source, in: host.session))
        #expect(f.base.delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        await delivery.work?.value
        let original = try #require(delivery.items.last)
        #expect(original.status == .uncertain && writes == 1)
        #expect(try f.bytes("uncertain.png") == image.bytes)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
        #expect(f.base.delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        host.session.commandBuffer.text = source
        drop = false
        #expect(!first.invokeResourceDelivery(.retry, input: .init(request: original.id)))
        await delivery.work?.value
        #expect(delivery.items.last?.id == original.id && delivery.items.last?.status == .delivered)
        #expect(host.session.commandBuffer.text == source && writes == 1)
        try await verifyChangedTarget(f, version: image.version, in: first, drop: { drop = $0 })
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))

        let reopened = try await f.base.open(host, create: false)
        #expect(reopened !== first && reopened.library == first.library && delivery.isRetired)
        #expect(reopened.resourceDelivery?.items.isEmpty == true)
        let other = "Later open workspace input"
        host.session.commandBuffer.text = other
        #expect(!action.invoke(.init(request: original.id)).success)
        #expect(throws: CoreResourceDeliveryFailure.invalidInput) { try delivery.recover(original.id, retry: true) }
        let block = try #require(CoreDocumentOperations.tableBlocks(in: record).first)
        #expect(!csvAction.invokeSaved(record, seen: block).success)
        #expect(host.session.commandBuffer.text == other && writes == 2)
        let fresh = try await f.deliver(f.originalCommand(image.version, output: "fresh.png"), in: reopened)
        #expect(fresh.status == .delivered && writes == 3)
        #expect(try f.bytes("fresh.png") == image.bytes)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func defaultsDoNotRegisterOutputOrAcceptUnknownFixedSource() async throws {
        let noTarget = try OrdinaryWorkspaceClipboardFixture()
        defer { noTarget.shutdown() }
        let plain = try noTarget.candidate()
        let absent = try await noTarget.open(plain, create: true)
        #expect(absent.resourceDelivery == nil)
        for id in ["resource.copy-original", "image.export-result", "content.table-export"] {
            #expect(absent.registry.action(for: .init(id)) == nil)
        }
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/image export-result --name absent.png", in: plain.session))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: plain.session))

        let f = try OrdinaryWorkspaceDeliveryFixture()
        defer { f.close() }
        let host = try f.base.candidate(deliveryTargets: f.targets)
        let workspace = try await f.base.open(host, create: true)
        let original = try await f.base.retainOCRImage(in: workspace), delivery = try #require(workspace.resourceDelivery)
        let missing = ContentVersionRef(object: original.version.object, contentRevision: .fresh())
        let command = f.originalCommand(missing, output: "missing.png")
        let result = try await f.deliver(command, in: workspace)
        #expect(result.status == .failed && host.session.commandBuffer.text == command)
        #expect(!FileManager.default.fileExists(atPath: f.targets.exportRoot.appendingPathComponent("missing.png").path))
        let foreign = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        #expect(throws: CoreResourceDeliveryFailure.invalidInput) { try delivery.begin(source: foreign) }
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func verifyChangedTarget(
        _ f: OrdinaryWorkspaceDeliveryFixture, version: ContentVersionRef, in workspace: CoreWorkspaceSession, drop: (Bool) -> Void
    ) async throws {
        let delivery = try #require(workspace.resourceDelivery)
        drop(true)
        let original = try await f.deliver(f.originalCommand(version, output: "changed.png"), in: workspace)
        #expect(original.status == .uncertain)
        let replacement = Data("Different contents / 新内容".utf8)
        try replacement.write(to: f.targets.exportRoot.appendingPathComponent("changed.png"), options: .atomic)
        #expect(!workspace.invokeResourceDelivery(.retry, input: .init(request: original.id)))
        await delivery.work?.value
        #expect(delivery.items.last?.status == .conflicted && !delivery.canClose)
        #expect(try f.bytes("changed.png") == replacement)
        try #require(workspace.invokeResourceDelivery(.abandon, input: .init(request: original.id)))
        #expect(delivery.items.last?.status == .abandoned && delivery.canClose)
        drop(false)
        let collision = try await f.deliver(f.originalCommand(version, output: "changed.png"), in: workspace)
        let bytes = try f.bytes("changed.png")
        #expect(collision.status == .conflicted && bytes == replacement)
    }
}

@MainActor final class OrdinaryWorkspaceDeliveryFixture {
    let base: OrdinaryWorkspaceClipboardFixture
    let board: NSPasteboard
    let targets: OrdinaryDeliveryTargets
    let rows = [["one, two", "中文"], ["line\nbreak", "e\u{301}"]]
    let expectedCSV = Data("\"one, two\",\"中文\"\r\n\"line\nbreak\",\"e\u{301}\"\r\n".utf8)

    init() throws {
        base = try OrdinaryWorkspaceClipboardFixture()
        let identifier = try #require(Bundle.main.bundleIdentifier)
        let descriptor = try InteractiveQASessionDescriptor.create(identifier: identifier, sessionID: UUID(),
            temporary: base.disk.libraryRoot.deletingLastPathComponent())
        let name = "com.areachain.privacy-qa.delivery.ordinary-output." + UUID().uuidString
        board = NSPasteboard(name: .init(name))
        targets = try .init(testSession: descriptor, pasteboard: CoreResourceDeliveryPasteboard(name: name))
    }

    func close() { board.releaseGlobally(); base.shutdown() }

    func bytes(_ name: String) throws -> Data { try Data(contentsOf: targets.exportRoot.appendingPathComponent(name)) }

    func originalCommand(_ source: ContentVersionRef, output: String) -> String {
        "/resource export-original id:\(source.object.library.rawValue)/\(source.object.object.rawValue)"
            + " --version \(source.contentRevision.rawValue) --name \(output)"
    }

    func deliver(_ command: String, in workspace: CoreWorkspaceSession) async throws -> CoreResourceDeliveryItem {
        workspace.tasks.commandDraft = command
        #expect(!workspace.submit(command))
        let delivery = try #require(workspace.resourceDelivery)
        await delivery.work?.value
        return try #require(delivery.items.last)
    }

    func verifyOriginal(_ version: ContentVersionRef, bytes: Data, in workspace: CoreWorkspaceSession) async throws {
        let delivery = try #require(workspace.resourceDelivery)
        workspace.startResourcePreview(.fixed(version))
        await workspace.resourcePreviewWork?.value
        #expect(!workspace.invokeResourceDelivery(.copyOriginal, input: .init(source: version)))
        await delivery.work?.value
        let item = try #require(board.pasteboardItems?.first)
        #expect(item.data(forType: .png) == bytes && delivery.items.last?.status == .delivered)
        #expect(!workspace.invokeResourceDelivery(.copyReference, input: .init(source: version)))
        await delivery.work?.value
        #expect(board.string(forType: .string) == CoreResourceDeliverySession.referenceText(version))
        workspace.tasks.commandDraft = "Keep another input visible"
        #expect(!workspace.submit(originalCommand(version, output: "original.png")))
        await delivery.work?.value
        let original = try #require(delivery.items.last)
        let exported = try self.bytes("original.png")
        #expect(original.status == .delivered && exported == bytes)
        #expect(workspace.tasks.commandDraft == "Keep another input visible")
    }

    func openAndCrop(_ source: ContentVersionRef, in workspace: CoreWorkspaceSession) async throws {
        let editor = try #require(workspace.imageEdits)
        #expect(!workspace.invokeImageEdit(.open, input: .init(source: source)))
        await editor.work?.value
        await workspace.resourcePreviewWork?.value
        let command = "/image crop --rect 0,0,1400,800"
        workspace.tasks.commandDraft = command
        try #require(workspace.submit(command))
        await editor.activeDraftPersistenceWork?.value
    }

    func saveTable(owner: String, in workspace: CoreWorkspaceSession) throws -> ContentDocument {
        func command(_ source: String) -> Bool {
            workspace.tasks.commandDraft = source
            return workspace.submit(source)
        }
        try #require(command("/\(owner) create --title Owner"))
        try #require(command("/\(owner) open Owner"))
        let editor = try #require(owner == "task" ? workspace.tasks.activeEditDraft?.document : workspace.records.activeDraft?.document)
        let table = try CoreDocumentOperations.table(rows: rows)
        let block = try ContentBlock(id: .fresh(), content: .table(table))
        try editor.stage(.insert(block, before: nil))
        try #require(command("/\(owner) draft-save @current"))
        if owner == "task" { return try workspace.tasks.readTarget(.name("Owner")).document }
        return try workspace.records.readTarget(.name("Owner")).document
    }

    func verifyPixels(_ name: String, width: Int, height: Int, media: String?) throws {
        let data = try bytes(name)
        let imageSource = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        #expect(image.width == width && image.height == height)
        #expect(media == (name.hasSuffix(".jpg") ? "image/jpeg" : "image/png"))
    }
}

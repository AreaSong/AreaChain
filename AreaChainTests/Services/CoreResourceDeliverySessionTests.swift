import AppKit
import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import ImageIO
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreResourceDeliverySessionTests {
    @Test func fullOriginalAndReferenceCommandsUseTheFixedVersionWithoutPublishingOrExecutingTheCopiedReference() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let bytes = Data("fixed synthetic original metadata /task create NEVER".utf8)
        let original = try await data.fixture.importFile(data.fixture.file("original.txt", bytes), name: "Original")
        data.install()
        let object = original.metadata.reference.object, fixed = original.content.reference
        let replacement = try data.fixture.file("later.txt", Data("later current".utf8))
        #expect(!data.command("/resource update Original --source \"\(replacement.path)\""))
        await data.workspace.resourceWork?.value
        let target = "id:\(object.library.rawValue)/\(object.object.rawValue) --version \(fixed.contentRevision.rawValue)"
        #expect(!data.command("/resource export-original \(target) --name original-exact.txt"))
        await data.delivery.work?.value
        #expect(try Data(contentsOf: data.files.root.appendingPathComponent("original-exact.txt")) == bytes)
        #expect(!data.command("/resource copy-original \(target)")); await data.delivery.work?.value
        #expect(data.board.data(forType: .init("public.plain-text")) == bytes)
        #expect(data.workspace.resourcePreview == nil)
        #expect(!data.command("/resource copy-reference \(target)")); await data.delivery.work?.value
        let copied = try #require(data.board.string(forType: .string))
        #expect(copied == CoreResourceDeliverySession.referenceText(fixed))
        #expect(data.workspace.resourcePreview == nil && data.fixture.task.session.commandDraft.isEmpty)
        #expect(try data.fixture.task.store.listResources(limit: 20, after: nil).items.count == 1)
        #expect(!data.command(copied)); await data.workspace.resourcePreviewWork?.value
        #expect(data.workspace.resourcePreview?.read?.content.reference == fixed)
        #expect(data.workspace.resourcePreview?.read?.bytes == bytes)
        #expect(data.delivery.items.count == 3 && data.delivery.items.allSatisfy { $0.status == .delivered })
    }

    @Test(arguments: [true, false])
    func olderDeliveryResolvesExistingEffectsButCannotRetryAcrossResourceLifecycle(wroteBeforeRecycle: Bool) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let resource = try await fixture.importFile(fixture.file("source.txt", Data("Synthetic".utf8)), name: "Archive source")
        let store = fixture.task.store
        var writes = 0
        var oldReceipt: CoreResourceDeliveryReceipt?
        let effects = CoreResourceDeliveryEffects(changeCount: { 0 }, write: { _, _, payload in
            writes += 1
            if wroteBeforeRecycle { oldReceipt = .init(destination: "synthetic.txt", byteCount: payload.byteCount, digest: payload.digest) }
            throw CoreResourceDeliveryFailure.uncertain
        }, resolve: { _, _, _ in oldReceipt })
        let delivery = CoreResourceDeliverySession(resources: store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, effects: effects)
        let id = try delivery.begin(source: resource.content.reference, filename: "synthetic.txt")
        await delivery.work?.value
        #expect(delivery.items.first?.status == .uncertain && writes == 1)
        let peer = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? peer.close() }
        func change(_ seen: ResourceSnapshot, recycled: Bool) throws -> ResourceSnapshot {
            let mutation = ResourceStatusEdit(expected: seen.metadata.reference, newRevision: .fresh(),
                modifiedAt: seen.metadata.modifiedAt, recycled: recycled, effectiveAt: seen.metadata.modifiedAt)
            let result = try peer.commitResource(.init(reference: fixture.task.request(), mutation: .setRecycled(mutation)))
            guard case .committed(let receipt) = result else { throw CoreResourceDeliveryFailure.failed }
            return receipt.output
        }
        let tombstone = try change(resource, recycled: true)
        _ = try change(tombstone, recycled: false)
        try delivery.recover(id, retry: true)
        await delivery.work?.value
        #expect(writes == 1 && delivery.items.first?.id == id)
        #expect(delivery.items.first?.status == (wroteBeforeRecycle ? .delivered : .uncertain))
    }

    @Test func restoredResourceDoesNotUnlockAnExistingImageDraftButKeepsItsInput() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let resource = try await fixture.importFile(fixture.file("retained.png", fixture.image()), name: "Retained source")
        let store = fixture.task.store
        let images = CoreImageEditSession(resources: store, library: fixture.task.library, commandBuffer: fixture.task.session.commandBuffer,
            draftPersistence: .init(port: store))
        try images.open(resource.content.reference)
        await images.work?.value
        let draft = try #require(images.activeDraft)
        try images.append(.rotateClockwise90)
        #expect(await images.flushDrafts())
        let peer = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? peer.close() }
        var before = resource
        for recycled in [true, false] {
            let edit = ResourceStatusEdit(expected: before.metadata.reference, newRevision: .fresh(),
                modifiedAt: before.metadata.modifiedAt, recycled: recycled, effectiveAt: before.metadata.modifiedAt)
            let outcome = try peer.commitResource(.init(reference: fixture.task.request(), mutation: .setRecycled(edit)))
            guard case .committed(let receipt) = outcome else { Issue.record("Missing lifecycle result"); return }
            before = receipt.output
        }
        #expect(throws: ResourceValidation.unavailableLifecycle) { try images.append(.rotateClockwise90) }
        #expect(throws: ResourceValidation.unavailableLifecycle) { try images.undo() }
        #expect(throws: ResourceValidation.unavailableLifecycle) { try images.persistDraft() }
        draft.setField(.text, "Keep this input")
        #expect(await images.flushDrafts())
        #expect(draft.field(.text) == "Keep this input" && draft.operations == [.rotateClockwise90])
        #expect(try store.readImageEditDraft(draft.reference)?.body.fields.values[.text] == "Keep this input")
    }

    @Test func fullRenderedAndJPEGSaveCommandsShareExplicitParametersAndLeaveResourcesUnchangedUntilSave() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("edit.png", data.fixture.image()), name: "Image")
        data.install()
        try data.images.open(original.content.reference); await data.images.work?.value
        #expect(data.command("/image crop --rect 0,0,3,4"))
        for invalid in ["/image export-result --name bad.jpg --format jpeg", "/image save --format jpeg --quality nan --background 255,255,255",
                        "/image copy-result --format png --quality 1", "/image save --format jpeg --quality 0.8 --background 1,2,3,4"] {
            #expect(!data.command(invalid)); #expect(data.fixture.task.session.commandDraft == invalid)
        }
        #expect(!data.command("/image export-result --name exact.png")); await data.delivery.work?.value
        let png = try Data(contentsOf: data.files.root.appendingPathComponent("exact.png"))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)); #expect(image.width == 3 && image.height == 4)
        #expect(!data.command("/image copy-result --format jpeg --quality 0.7 --background 255,255,255")); await data.delivery.work?.value
        let jpeg = try #require(data.board.data(forType: .init("public.jpeg")))
        #expect(jpeg.starts(with: [0xff, 0xd8]))
        #expect(try data.fixture.task.store.readResource(original.metadata.reference.object) == original)
        #expect(try data.fixture.task.store.listImageEdits(limit: 20, after: nil).items.isEmpty)
        #expect(!data.command("/image save --format jpeg --quality 0.7 --background 255,255,255")); await data.images.work?.value
        #expect(data.images.messageKey == "image.edit.saved")
        let saved = try #require(data.fixture.task.store.listImageEdits(limit: 20, after: nil).items.first)
        #expect(saved.input.encoding == (try CoreImageOutputParameters.encoding(format: "jpeg", quality: "0.7", background: "255,255,255")))
        let currentValue = try data.fixture.task.store.readResource(original.metadata.reference.object)
        let current = try #require(currentValue)
        #expect(current.content.mediaType == "image/jpeg" && current.content.reference != original.content.reference)
        #expect(try data.fixture.task.store.openResource(.fixed(original.content.reference)).bytes == data.fixture.image())
        _ = await data.images.flushDrafts()
    }

    @Test(arguments: [false, true])
    func unknownDeliveryReusesOriginalPayloadTargetAndIdentityAfterCurrentDraftAndInputChange(afterEffect: Bool) async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("unknown.png", data.fixture.image()), name: "Unknown")
        let base = data.effects, counter = DeliveryRenderCounter()
        var writes: [UUID] = [], fail = true
        let effects = CoreResourceDeliveryEffects(changeCount: base.changeCount, write: { id, target, payload in
            writes.append(id)
            if fail {
                fail = false
                if afterEffect { _ = try await base.write(id, target, payload) }
                throw CoreResourceDeliveryFailure.uncertain
            }
            return try await base.write(id, target, payload)
        }, resolve: base.resolve)
        data.install(effects: effects, renderer: { plan, input, budget in
            counter.increment(); return try CoreImageEditRenderer().render(plan, input: input, budget: budget)
        })
        try data.images.open(original.content.reference); await data.images.work?.value
        try data.images.append(.crop(try .init(x: 0, y: 0, width: 3, height: 4)))
        #expect(!data.command("/image export-result --name frozen.png")); await data.delivery.work?.value
        let pending = try #require(data.delivery.items.first)
        #expect(pending.status == .uncertain && !data.delivery.canClose && !data.workspace.prepareToClose())
        let draft = try #require(data.images.activeDraft)
        try draft.append(.rotateClockwise90); draft.setField(.copyName, "later.png")
        let laterGeneration = draft.generation
        let newFile = try data.fixture.file("new-current.txt", Data("new current bytes".utf8))
        #expect(!data.command("/resource update Unknown --source \"\(newFile.path)\"")); await data.workspace.resourceWork?.value
        data.fixture.task.session.commandDraft = "later unique command input"
        try data.delivery.recover(pending.id, retry: true); await data.delivery.work?.value
        #expect(data.delivery.items.first?.id == pending.id && data.delivery.items.first?.status == .delivered)
        #expect(counter.count == 1 && writes.allSatisfy { $0 == pending.id } && writes.count == (afterEffect ? 1 : 2))
        let bytes = try Data(contentsOf: data.files.root.appendingPathComponent("frozen.png"))
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let output = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)); #expect(output.width == 3 && output.height == 4)
        #expect(!FileManager.default.fileExists(atPath: data.files.root.appendingPathComponent("later.png").path))
        #expect(draft.generation == laterGeneration && draft.operations.count == 2 && draft.preview == nil)
        #expect(data.fixture.task.session.commandDraft == "later unique command input")
        #expect(data.delivery.canClose)
        _ = await data.images.flushDrafts()
    }

    @Test func lateRenderDoesNotReplaceANewerDraftOrConsumeNewInputAndOldPreviewButtonsAreRejected() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("late.png", data.fixture.image()), name: "Late")
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        data.install(renderer: { plan, input, budget in
            barrier.pause(); return try CoreImageEditRenderer().render(plan, input: input, budget: budget)
        })
        try data.images.open(original.content.reference); await data.images.work?.value
        #expect(!data.command("/image export-result --name early.png"))
        try await barrier.wait()
        let draft = try #require(data.images.activeDraft)
        try draft.append(.rotateClockwise90); let generation = draft.generation
        data.fixture.task.session.commandDraft = "/image text --text later"
        barrier.release(); await data.delivery.work?.value
        #expect(draft.generation == generation && draft.operations == [.rotateClockwise90] && draft.preview == nil)
        #expect(data.fixture.task.session.commandDraft == "/image text --text later")
        let count = data.delivery.items.count
        #expect(!data.workspace.invokeResourceDelivery(.copyOriginal, input: .init(source: original.content.reference, previewID: UUID())))
        #expect(data.delivery.items.count == count)
        _ = await data.images.flushDrafts()
    }

    @Test func unknownRemainsProtectedAfterProbeIOFailureAndCancelledProbeUntilTheOriginalReceiptIsConfirmed() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("probe.txt", Data("probe original".utf8)), name: "Probe")
        let base = data.effects, barrier = CoreSearchBarrier(); defer { barrier.release() }
        var mode = 0, writes = 0
        let effects = CoreResourceDeliveryEffects(changeCount: base.changeCount, write: { id, target, payload in
            writes += 1; _ = try await base.write(id, target, payload); throw CoreResourceDeliveryFailure.uncertain
        }, resolve: { id, target, payload in
            if mode == 0 { throw CoreResourceDeliveryFailure.unavailable }
            if mode == 1 {
                let wait = Task.detached { barrier.pause() }
                await wait.value; try Task.checkCancellation()
            }
            return try await base.resolve(id, target, payload)
        })
        data.install(effects: effects)
        try data.delivery.begin(source: original.content.reference, filename: "probe.txt"); await data.delivery.work?.value
        let item = try #require(data.delivery.items.first)
        try data.delivery.recover(item.id, retry: false); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .uncertain && !data.delivery.canClose)
        mode = 1
        try data.delivery.recover(item.id, retry: true)
        try await barrier.wait(); data.delivery.cancel(); barrier.release(); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .uncertain && !data.delivery.canClose && !data.workspace.prepareToClose())
        mode = 2
        try data.delivery.recover(item.id, retry: true); await data.delivery.work?.value
        #expect(writes == 1 && data.delivery.canClose && data.delivery.items.first?.status == .delivered)
        #expect(try Data(contentsOf: data.files.root.appendingPathComponent("probe.txt")) == Data("probe original".utf8))
    }

    @Test func switchingJPEGBackToPNGPreservesRawParametersAndRestoresThemFromARealReopenedDraft() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("switch.png", data.fixture.image()), name: "Switch")
        data.install(); try data.images.open(original.content.reference); await data.images.work?.value
        let draft = try #require(data.images.activeDraft)
        draft.setField(.format, "jpeg"); draft.setField(.jpegQuality, "0.625"); draft.setField(.jpegBackground, "12,34,56")
        let jpeg = try CoreImageOutputParameters.encoding(format: "jpeg", quality: "0.625", background: "12,34,56")
        #expect(try CoreImageOutputParameters.draftEncoding(draft) == jpeg)
        draft.setField(.format, "png")
        #expect(try CoreImageOutputParameters.draftEncoding(draft) == .png)
        let flushed = await data.images.flushDrafts(); try #require(flushed)
        data.workspace.dismissPreview(); try data.fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: data.fixture.task.root, scope: .init(library: data.fixture.task.library))
        defer { try? reopened.close() }
        let buffer = CoreCommandBuffer(), restored = CoreImageEditSession(resources: reopened, library: data.fixture.task.library,
            commandBuffer: buffer, publications: .init(port: reopened), draftPersistence: .init(port: reopened))
        try restored.restoreDraft(draft.reference); await restored.work?.value
        let value = try #require(restored.activeDraft)
        #expect(value.field(.format) == "png" && value.field(.jpegQuality) == "0.625" && value.field(.jpegBackground) == "12,34,56")
        try restored.save(mode: .copy, format: CoreImageOutputParameters.draftEncoding(value), name: "Restored PNG"); await restored.work?.value
        #expect(restored.messageKey == "image.edit.saved")
        let saved = try #require(reopened.listImageEdits(limit: 10, after: nil).items.first)
        #expect(saved.input.encoding == .png)
        value.setField(.format, "jpeg")
        #expect(try CoreImageOutputParameters.draftEncoding(value) == jpeg)
        _ = await restored.flushDrafts()
    }

    @Test func confirmedClipboardConflictRequiresExplicitStopWithoutOverwritingTheNewBoardOrClaimingAnUndo() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("conflict.txt", Data("original conflict".utf8)), name: "Conflict")
        let base = data.effects
        var writes = 0
        data.install(effects: .init(changeCount: base.changeCount, write: { id, target, payload in
            writes += 1; _ = try await base.write(id, target, payload); throw CoreResourceDeliveryFailure.uncertain
        }, resolve: base.resolve))
        try data.delivery.begin(source: original.content.reference, reference: true); await data.delivery.work?.value
        let item = try #require(data.delivery.items.first)
        #expect(throws: CoreResourceDeliveryFailure.uncertain) { try data.delivery.begin(source: original.content.reference) }
        #expect(throws: CoreResourceDeliveryFailure.invalidInput) { try data.delivery.abandonConflict(item.id) }
        data.board.clearContents(); data.board.setString("new owned clipboard", forType: .string)
        let before = data.pasteboard.changeCount
        #expect(!data.command("/delivery retry \(item.id)")); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .conflicted && !data.delivery.canClose)
        #expect(data.command("/delivery abandon \(item.id)"))
        #expect(data.delivery.items.first?.status == .abandoned && data.delivery.canClose && writes == 1)
        #expect(throws: CoreResourceDeliveryFailure.invalidInput) { try data.delivery.recover(item.id, retry: true) }
        #expect(data.pasteboard.changeCount == before && data.board.string(forType: .string) == "new owned clipboard")
        #expect(data.delivery.items.first?.receipt == nil && data.delivery.messageKey == "image.delivery.abandoned")
    }

    @Test(arguments: [false, true])
    func unknownFileWhosePublishedTargetChangedCanBeExplicitlyStoppedWithoutChangingExternalBytes(hardLink: Bool) async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("file-conflict.txt", Data("original".utf8)), name: "File conflict")
        let base = data.effects
        data.install(effects: .init(changeCount: base.changeCount, write: { id, target, payload in
            _ = try await base.write(id, target, payload); throw CoreResourceDeliveryFailure.uncertain
        }, resolve: base.resolve))
        try data.delivery.begin(source: original.content.reference, filename: "conflict.txt"); await data.delivery.work?.value
        let item = try #require(data.delivery.items.first), url = data.files.root.appendingPathComponent("conflict.txt")
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        if hardLink { try FileManager.default.linkItem(at: url, to: data.files.root.appendingPathComponent("external-hardlink.txt")) }
        else {
            let writer = try FileHandle(forWritingTo: url)
            try writer.write(contentsOf: Data("external".utf8)); try writer.synchronize(); try writer.close()
        }
        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        #expect(before == after)
        try data.delivery.recover(item.id, retry: true); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .conflicted && !data.delivery.canClose)
        #expect(data.command("/delivery abandon \(item.id)"))
        #expect(data.delivery.canClose && data.delivery.items.first?.status == .abandoned)
        #expect(try Data(contentsOf: url) == Data((hardLink ? "original" : "external").utf8))
    }

    @Test func temporarilyUnreadablePublishedFileDoesNotBecomeAnAbandonableConflict() async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("access.txt", Data("temporarily unreadable".utf8)), name: "Access")
        let base = data.effects
        data.install(effects: .init(changeCount: base.changeCount, write: { id, target, payload in
            _ = try await base.write(id, target, payload); throw CoreResourceDeliveryFailure.uncertain
        }, resolve: base.resolve))
        try data.delivery.begin(source: original.content.reference, filename: "access.txt"); await data.delivery.work?.value
        let item = try #require(data.delivery.items.first), url = data.files.root.appendingPathComponent("access.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        try data.delivery.recover(item.id, retry: true); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .uncertain && !data.delivery.canClose)
        #expect(throws: CoreResourceDeliveryFailure.invalidInput) { try data.delivery.abandonConflict(item.id) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try data.delivery.recover(item.id, retry: true); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .delivered && data.delivery.canClose)
    }

    @Test(arguments: [false, true])
    func pasteboardWriteWithAnUnconfirmedCountAndUnavailableItemsOrBytesKeepsTheOriginalRequestProtected(reportedSuccess: Bool) async throws {
        let data = try DeliveryWorkspaceFixture(); defer { data.close() }
        let original = try await data.fixture.importFile(data.fixture.file("pasteboard-io.txt", Data("owned IO".utf8)), name: "Board IO")
        var mode = 0, writes = 0
        let board = data.board
        var io = CoreResourceDeliveryPasteboardIO(board: board)
        io.write = { items in
            writes += 1; board.clearContents(); _ = board.writeObjects(items); return reportedSuccess
        }
        io.items = { mode == 0 ? nil : board.pasteboardItems }
        io.data = { mode == 1 ? nil : $0.data(forType: $1) }
        let sink = try CoreResourceDeliveryPasteboard(name: data.pasteboard.name, io: io)
        data.install(effects: .init(files: data.files, pasteboard: sink))
        try data.delivery.begin(source: original.content.reference, reference: true); await data.delivery.work?.value
        let item = try #require(data.delivery.items.first), written = sink.changeCount
        #expect(data.delivery.items.first?.status == .uncertain && !data.delivery.canClose)
        for unreadable in [0, 1] {
            mode = unreadable
            try data.delivery.recover(item.id, retry: true); await data.delivery.work?.value
            #expect(data.delivery.items.first?.status == .uncertain && !data.delivery.canClose)
            #expect(throws: CoreResourceDeliveryFailure.invalidInput) { try data.delivery.abandonConflict(item.id) }
            #expect(sink.changeCount == written && writes == 1)
        }
        mode = 2
        try data.delivery.recover(item.id, retry: true); await data.delivery.work?.value
        #expect(data.delivery.items.first?.status == .delivered && data.delivery.canClose && writes == 1)
        #expect(data.board.string(forType: .string) == CoreResourceDeliverySession.referenceText(original.content.reference))
    }
}

@MainActor final class DeliveryWorkspaceFixture {
    let fixture: CoreResourceWorkspaceFixture
    let descriptor: InteractiveQASessionDescriptor
    let files: CoreResourceDeliveryFiles
    let pasteboard: CoreResourceDeliveryPasteboard
    let board: NSPasteboard
    let effects: CoreResourceDeliveryEffects
    let images: CoreImageEditSession
    private(set) var delivery: CoreResourceDeliverySession!
    private(set) var workspace: CoreWorkspaceSession!
    init() throws {
        fixture = try CoreResourceWorkspaceFixture()
        descriptor = try .create(identifier: try #require(Bundle.main.bundleIdentifier), sessionID: UUID(), temporary: fixture.task.root)
        files = try .testing(session: descriptor)
        let name = "com.areachain.privacy-qa.delivery." + UUID().uuidString
        pasteboard = try .init(name: name); board = NSPasteboard(name: .init(name))
        effects = .init(files: files, pasteboard: pasteboard)
        images = .init(resources: fixture.task.store, library: fixture.task.library, commandBuffer: fixture.task.session.commandBuffer,
            publications: .init(port: fixture.task.store), draftPersistence: .init(port: fixture.task.store))
    }
    func install(effects: CoreResourceDeliveryEffects? = nil,
                 renderer: @escaping @Sendable (ImageEditDefinition, ResourceVersionRead, CoreImageRenderBudget) throws -> CoreImageEditOutput = {
                     try CoreImageEditRenderer().render($0, input: $1, budget: $2)
                 }) {
        delivery = .init(resources: fixture.task.store, library: fixture.task.library, commandBuffer: fixture.task.session.commandBuffer,
            effects: effects ?? self.effects, renderer: renderer)
        workspace = .init(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources,
            resourceSourceReader: fixture.workspace.resourceSourceReader, imageEdits: images, resourceDelivery: delivery)
        workspace.navigation.selectedTab = .attachments
    }
    func command(_ text: String) -> Bool { fixture.task.session.commandDraft = text; return fixture.task.session.submitCommand() }
    func close() { delivery?.cancel(); workspace?.dismissPreview(); board.releaseGlobally(); fixture.close() }
}

private final class DeliveryRenderCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func increment() { lock.lock(); value += 1; lock.unlock() }
}

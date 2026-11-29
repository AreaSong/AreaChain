import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryWorkspaceImageOCRTests {
    @Test func retainedFixedImageDraftEditVisionAndRecordRecoverAtTheSameLibrary() async throws {
        let f = try OrdinaryWorkspaceClipboardFixture()
        defer { f.shutdown() }
        let host = try f.candidate()
        let first = try await f.open(host, create: true)
        let original = try await f.retainOCRImage(in: first)
        let images = try #require(first.imageEdits)
        let retiredImage = try #require(first.registry.action(for: "image.open") as? CoreImageEditAction)
        let retiredOCR = try #require(first.registry.action(for: "ocr.recognize") as? CoreOCRAction)
        let retiredOutput = try #require(first.registry.action(for: "ocr.new-record") as? CoreOCROutputAction)
        #expect(first.registry.action(for: "ocr.copy") == nil && first.resourceDelivery == nil && first.capture == nil)
        try await openAndCrop(original.version, in: first)
        let draft = try #require(images.activeDraft)
        let draftRef = draft.reference, oldOperations = draft.operations
        await images.activeDraftPersistenceWork?.value
        #expect(draft.isDurable)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))

        let second = try await f.open(host, create: false)
        #expect(second.library == first.library && second !== first)
        let currentImages = try #require(second.imageEdits)
        try await restoreDraft(draftRef, in: second)
        #expect(currentImages.activeDraft?.operations == oldOperations)
        #expect(!retiredImage.invoke(.init(source: original.version)).success)
        #expect(!retiredOCR.invoke(.init(sources: [original.version])).success)
        #expect(!retiredOutput.invoke(.init(title: "Old host output")).success)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/image save --format png", in: host.session) == false)
        await currentImages.work?.value
        await currentImages.activeDraftPersistenceWork?.value
        let resources = try #require(second.resources)
        let current = try resources.readTarget(.reference(original.version.object)).content.reference
        #expect(current.object == original.version.object && current != original.version)
        let oldRead = try await resources.openContent(.fixed(original.version))
        let editedRead = try await resources.openContent(.fixed(current))
        #expect(oldRead.bytes == original.bytes && editedRead.bytes != original.bytes && editedRead.bytes != nil)
        let output = try await recognizeAndSave(current, in: second)
        try retainCurrentRecordChanges(output.record, in: second)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
        let reopened = try await f.open(host, create: false)
        try await verifyReopened(output, current: current, in: reopened)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func namedCopyRequiresAConfirmedWriteAndNeverConsumesOtherInput() async throws {
        let f = try OrdinaryWorkspaceClipboardFixture()
        defer { f.shutdown() }
        let name = "com.areachain.privacy-qa.delivery.ordinary-ocr." + UUID().uuidString
        let board = NSPasteboard(name: .init(name))
        defer { board.releaseGlobally() }
        var io = CoreResourceDeliveryPasteboardIO(board: board)
        let write = io.write
        var fail = true, writes = 0
        io.write = { items in
            writes += 1
            return !fail && write(items)
        }
        let host = try f.candidate(ocrOutput: CoreResourceDeliveryPasteboard(name: name, io: io))
        let workspace = try await f.open(host, create: true)
        let image = try await f.retainOCRImage(in: workspace)
        let ocr = try #require(workspace.ocr)
        #expect(ocr.canCopy && workspace.registry.action(for: "ocr.copy") != nil)
        #expect(!workspace.invokeOCR(.recognize, input: .init(sources: [image.version])))
        await ocr.work?.value
        await workspace.resourcePreviewWork?.value
        let job = try #require(ocr.activeJob)
        let text = try ocr.draft(job: job.definition.reference, ordinal: 0).text
        #expect(text.localizedCaseInsensitiveContains("ORANGE"))
        let copy = "/ocr copy @current"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(copy, in: host.session))
        #expect(workspace.messageKey == "ocr.copy.failed" && host.session.commandBuffer.text == copy && writes == 1)
        fail = false
        host.session.commandBuffer.text = "Keep this unsubmitted input"
        #expect(workspace.submit(copy))
        #expect(board.string(forType: .string) == text && writes == 2)
        #expect(workspace.messageKey == "ocr.copied" && host.session.commandBuffer.text == "Keep this unsubmitted input")
        #expect(OrdinaryLibraryWorkspaceFixture.submit(copy, in: host.session))
        #expect(host.session.commandBuffer.text.isEmpty)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func openAndCrop(_ version: ContentVersionRef, in workspace: CoreWorkspaceSession) async throws {
        let images = try #require(workspace.imageEdits)
        workspace.startResourcePreview(.fixed(version))
        await workspace.resourcePreviewWork?.value
        #expect(workspace.resourcePreview?.read?.content.reference == version)
        #expect(!workspace.invokeImageEdit(.open, input: .init(source: version)))
        await images.work?.value
        #expect(images.activeDraft?.source == version)
        let crop = "/image crop --rect 0,0,1400,800"
        workspace.tasks.commandDraft = crop
        try #require(workspace.submit(crop))
        #expect(images.activeDraft?.operations.count == 1)
    }

    private func restoreDraft(_ reference: ImageEditDraftRef, in workspace: CoreWorkspaceSession) async throws {
        let images = try #require(workspace.imageEdits)
        #expect(images.activeDraft == nil)
        #expect(!workspace.invokeImageEdit(.drafts))
        await images.work?.value
        #expect(images.storedDrafts.contains { $0.reference == reference })
        #expect(!workspace.invokeImageEdit(.restoreDraft, input: .init(storedDraft: reference)))
        await images.work?.value
        await workspace.resourcePreviewWork?.value
    }

    private struct Output {
        let job: OCRJobRef
        let request: CommitRequestRef
        let record: ObjectRef
    }

    private func recognizeAndSave(_ version: ContentVersionRef, in workspace: CoreWorkspaceSession) async throws -> Output {
        let ocr = try #require(workspace.ocr)
        #expect(!workspace.invokeOCR(.recognize, input: .init(sources: [version])))
        await ocr.work?.value
        await workspace.resourcePreviewWork?.value
        let job = try #require(ocr.activeJob)
        #expect(job.isComplete && job.pages.first?.input.source == version)
        #expect(job.pages.first?.text?.localizedCaseInsensitiveContains("ORANGE") == true)
        #expect(workspace.records.items.isEmpty)
        #expect(!workspace.invokeOCROutput(.newRecord, input: .init(title: "Ordinary OCR record")))
        await ocr.work?.value
        let saved = try workspace.records.readTarget(.name("Ordinary OCR record"))
        #expect(saved.document.relations.first?.target == .fixed(version))
        let request = try #require(ocr.activeJob?.bindings.first?.request.reference)
        try #require(workspace.invokeSearch(.query, input: .init(text: "Ordinary OCR record")))
        await workspace.search?.pendingOperation?.value
        let object = saved.metadata.reference.object
        try #require(workspace.invokeSearch(.open, input: .init(object: object, source: workspace.search?.source)))
        await workspace.search?.pendingOperation?.value
        #expect(workspace.preview?.object.owner.object == object)
        return Output(job: job.definition.reference, request: request, record: object)
    }

    private func retainCurrentRecordChanges(_ record: ObjectRef, in workspace: CoreWorkspaceSession) throws {
        try #require(workspace.invokeRecord(.open, input: .init(target: record)))
        let draft = try #require(workspace.records.activeDraft)
        let note = try ContentBlock(id: .fresh(), content: .paragraph("Later saved correction"))
        try draft.document.stage(.insert(note, before: nil))
        try #require(workspace.records.save(draft))
    }

    private func verifyReopened(_ result: Output, current: ContentVersionRef, in workspace: CoreWorkspaceSession) async throws {
        let ocr = try #require(workspace.ocr)
        #expect(ocr.activeJob == nil && workspace.imageEdits?.activeDraft == nil)
        #expect(!workspace.invokeOCR(.results, input: .init(sources: [current])))
        await ocr.work?.value
        #expect(ocr.listed == [result.job])
        #expect(!workspace.invokeOCR(.open, input: .init(job: result.job)))
        await ocr.work?.value
        #expect(ocr.activeJob?.definition.pages.first?.source == current)
        #expect(ocr.activeJob?.bindings.first?.request.reference == result.request)
        #expect(!workspace.invokeOCROutput(.resolve, input: .init(job: result.job, request: result.request)))
        await ocr.work?.value
        #expect(ocr.outputs?.states[result.request] == .completed(result.record))
        let restored = try workspace.records.readTarget(.reference(result.record))
        #expect(restored.document.relations.first?.target == .fixed(current))
        #expect(restored.document.blocks.contains { $0.content == .paragraph("Later saved correction") })
        #expect(workspace.records.items.count == 1)
    }
}

extension OrdinaryWorkspaceClipboardFixture {
    func retainOCRImage(in workspace: CoreWorkspaceSession) async throws -> (version: ContentVersionRef, bytes: Data) {
        let clipboard = try #require(workspace.clipboard)
        let bytes = try CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["ORANGE STUDIO", "LOCAL SOURCE"]))
        try seedPNG(bytes)
        try #require(workspace.invokeClipboard(.observe))
        let observation = try #require(clipboard.observations.first)
        #expect(!workspace.invokeClipboard(.retain, input: .init(observation: observation.id, name: "Local OCR image")))
        await clipboard.work?.value
        let original = try #require(clipboard.retentions.first)
        return (try clipboard.published(original.input.reference), bytes)
    }
}

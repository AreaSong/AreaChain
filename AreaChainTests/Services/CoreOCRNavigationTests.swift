import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreOCRNavigationTests {
    @Test func selectingPDFResultPageChangesTheFixedResourcePreviewAndKeepsTheResultPanelScope() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let (job, image, pdf) = try await multiSource(fixture)
        let ocr = try #require(fixture.ocr)
        let oldPreview = try #require(fixture.workspace.resourcePreview)
        #expect(oldPreview.reference.object == image.content.reference.object)
        #expect(fixture.workspace.invokeOCR(.page, input: .init(job: job.definition.reference, ordinal: 2,
            previewID: oldPreview.id, expectedJob: job.definition.reference)))
        await fixture.workspace.resourcePreviewWork?.value
        #expect(ocr.selectedOrdinal == 2 && ocr.visibleSource == pdf.content.reference)
        #expect(fixture.workspace.resourcePreview?.reference == .fixed(pdf.content.reference))
        #expect(fixture.workspace.resourcePreview?.page == 2)
        #expect(fixture.workspace.resourcePreview?.read?.content.reference == pdf.content.reference)
        guard case .pdf(_, let number, let count) = fixture.workspace.resourcePreview?.visual else {
            Issue.record("the selected fixed PDF page was not actually rendered"); return
        }
        #expect(number == 2 && count == 2)
        let current = fixture.workspace.resourcePreview?.id
        #expect(!fixture.workspace.invokeOCR(.page, input: .init(job: job.definition.reference, ordinal: 0,
            previewID: oldPreview.id, expectedJob: job.definition.reference)))
        #expect(ocr.selectedOrdinal == 2 && fixture.workspace.resourcePreview?.id == current)
    }

    @Test func aLaterExplicitPageIntentInvalidatesAnOlderJobReadInBothControllers() async throws {
        var controlled: CoreOCRNavigationPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRNavigationPort(store); controlled = port; return port
        }); defer { controlled?.release(); fixture.close() }
        let (first, image, pdf) = try await multiSource(fixture)
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        try ocr.start(sources: [pdf.content.reference], pages: .explicit([1]), configuration: CoreOCRAction.configuration())
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let olderReadTarget = try #require(ocr.activeJob)
        try ocr.open(first.definition.reference); await ocr.work?.value
        fixture.workspace.startResourcePreview(.fixed(image.content.reference)); await fixture.workspace.resourcePreviewWork?.value
        let barrier = port.holdRead(olderReadTarget.definition.reference)
        #expect(!fixture.workspace.invokeOCR(.open, input: .init(job: olderReadTarget.definition.reference)))
        let older = ocr.work
        try await barrier.wait()
        #expect(fixture.command("/ocr page @current --page 3"))
        port.release(); await older?.value; await fixture.workspace.resourcePreviewWork?.value
        #expect(ocr.selected == first.definition.reference && ocr.selectedOrdinal == 2)
        #expect(ocr.visibleSource == pdf.content.reference)
        #expect(fixture.workspace.resourcePreview?.reference == .fixed(pdf.content.reference) && fixture.workspace.resourcePreview?.page == 2)
    }

    @Test func explicitFirstPageAndOpeningTheJobUseTheInputPageAndCloseRejectsLatePublication() async throws {
        var controlled: CoreOCRNavigationPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRNavigationPort(store); controlled = port; return port
        }); defer { controlled?.release(); fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let pdf = try await fixture.importFile(try fixture.file("first-page.pdf", CoreOCRAdapterFixture.pdf(
            [["FIRST INPUT PAGE"], ["EXPLICIT SECOND INPUT"]])), name: "Explicit PDF")
        #expect(!fixture.command("/ocr recognize \"Explicit PDF\" --pages 2"))
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let job = try #require(ocr.activeJob)
        #expect(job.definition.pages[0].page == 2 && fixture.workspace.resourcePreview?.page == 2)
        let oldSelection = try #require(ocr.selectionSource)
        #expect(fixture.workspace.invokeOCR(.page, input: .init(job: job.definition.reference, ordinal: 0, selectionSource: oldSelection)))
        await fixture.workspace.resourcePreviewWork?.value
        let preview = try #require(fixture.workspace.resourcePreview)
        #expect(!fixture.workspace.invokeOCR(.page, input: .init(job: job.definition.reference, ordinal: 0,
            previewID: preview.id, selectionSource: oldSelection)))
        #expect(!fixture.workspace.invokeOCR(.open, input: .init(job: job.definition.reference)))
        await ocr.work?.value
        for _ in 0..<100 where fixture.workspace.resourcePreview == nil { await Task.yield() }
        await fixture.workspace.resourcePreviewWork?.value
        #expect(fixture.workspace.resourcePreview?.page == 2 && fixture.workspace.resourcePreview?.read?.content.reference == pdf.content.reference)
        let barrier = port.holdRead(job.definition.reference)
        #expect(!fixture.workspace.invokeOCR(.open, input: .init(job: job.definition.reference)))
        let held = ocr.work
        try await barrier.wait()
        #expect(fixture.command("/content close"))
        port.release(); await held?.value; await Task.yield()
        #expect(!fixture.workspace.hasPreview && ocr.completedReadOperation == nil)
    }

    @Test func anOlderMissingJobReadCannotOverwriteTheLaterPageFeedback() async throws {
        var controlled: CoreOCRNavigationPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRNavigationPort(store); controlled = port; return port
        }); defer { controlled?.release(); fixture.close() }
        let (first, _, pdf) = try await multiSource(fixture)
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let missing = OCRJobRef(library: fixture.task.library, invocation: .fresh())
        let barrier = port.holdRead(missing)
        #expect(!fixture.workspace.invokeOCR(.open, input: .init(job: missing)))
        let held = ocr.work
        try await barrier.wait()
        #expect(fixture.command("/ocr page @current --page 3"))
        let feedback = ocr.messageKey
        port.release(); await held?.value; await fixture.workspace.resourcePreviewWork?.value
        #expect(ocr.selected == first.definition.reference && ocr.selectedOrdinal == 2 && ocr.messageKey == feedback)
        #expect(fixture.workspace.resourcePreview?.read?.content.reference == pdf.content.reference)
    }

    @Test func closeAfterAReadCompletesStillInvalidatesTheHeldProductionPresentationCallback() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let (job, _, _) = try await multiSource(fixture)
        let ocr = try #require(fixture.ocr)
        fixture.workspace.dismissPreview()
        let intent = fixture.workspace.previewIntentID
        try ocr.open(job.definition.reference)
        let operation = ocr.readOperationID
        await ocr.work?.value
        #expect(ocr.phase == .idle && ocr.completedReadOperation == operation && !fixture.workspace.hasPreview)
        #expect(fixture.command("/content close"))
        #expect(!fixture.workspace.revealOCRRead(job: job.definition.reference, previewIntent: intent, operation: operation))
        #expect(!fixture.workspace.hasPreview && ocr.completedReadOperation == nil)
    }

    @Test func unavailableSelectedFixedSourceClearsOldPixelsWithoutChangingOCRResults() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let (job, _, pdf) = try await multiSource(fixture)
        let ocr = try #require(fixture.ocr)
        fixture.resources.replacePort(CoreOCRPreviewFailurePort(fixture.task.store, missing: pdf.content.reference))
        #expect(fixture.workspace.invokeOCR(.page, input: .init(job: job.definition.reference, ordinal: 2)))
        await fixture.workspace.resourcePreviewWork?.value
        #expect(fixture.workspace.resourcePreview?.reference == .fixed(pdf.content.reference) && fixture.workspace.resourcePreview?.page == 2)
        #expect(fixture.workspace.resourcePreview?.read == nil && fixture.workspace.resourcePreview?.visual == nil)
        #expect(fixture.workspace.resourcePreview?.errorKey == "resources.preview.versionUnavailable")
        #expect(ocr.visibleSource == pdf.content.reference && ocr.activeJob == job)
    }

    private func multiSource(_ fixture: CoreResourceWorkspaceFixture) async throws -> (OCRJobSnapshot, ResourceSnapshot, ResourceSnapshot) {
        let image = try await fixture.importFile(try fixture.file("navigation.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["NAVIGATION IMAGE"]))), name: "Navigation image")
        let pdf = try await fixture.importFile(try fixture.file("navigation.pdf", CoreOCRAdapterFixture.pdf(
            [["NAVIGATION FIRST"], ["NAVIGATION SECOND"]])), name: "Navigation PDF")
        let ocr = try #require(fixture.ocr)
        try ocr.start(sources: [image.content.reference, pdf.content.reference], configuration: CoreOCRAction.configuration())
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let job = try #require(ocr.activeJob)
        #expect(job.isComplete)
        return (job, image, pdf)
    }
}

final class CoreOCRNavigationPort: OCRPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var target: OCRJobRef?
    private var barrier: CoreSearchBarrier?
    init(_ store: TemporaryTaskStore) { self.store = store }
    func holdRead(_ reference: OCRJobRef) -> CoreSearchBarrier {
        lock.lock(); defer { lock.unlock() }; target = reference
        let value = CoreSearchBarrier(); barrier = value; return value
    }
    func release() { lock.lock(); let value = barrier; lock.unlock(); value?.release() }
    func readOCRJob(_ reference: OCRJobRef) throws -> OCRJobSnapshot? {
        lock.lock(); let held = target == reference ? barrier : nil; lock.unlock()
        let value = try store.readOCRJob(reference); held?.pause(); return value
    }
    func listOCRJobs(source: ContentVersionRef, limit: Int, after: InvocationID?) throws -> OCRJobPage {
        try store.listOCRJobs(source: source, limit: limit, after: after)
    }
    func commitOCR(_ request: LocalOCRRequest) throws -> CommitOutcome<OCRJobSnapshot> { try store.commitOCR(request) }
    func resolveOCR(_ reference: CommitRequestRef) throws -> CommitOutcome<OCRJobSnapshot>? { try store.resolveOCR(reference) }
}

final class CoreOCRPreviewFailurePort: ResourcePersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let missing: ContentVersionRef
    init(_ store: TemporaryTaskStore, missing: ContentVersionRef) { self.store = store; self.missing = missing }
    func openResource(_ reference: ContentReference) throws -> ResourceRead {
        if reference == .fixed(missing) { throw ResourceValidation.versionUnavailable }
        return try store.openResource(reference)
    }
    func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead { try store.openResourceVersion(reference) }
    func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot? { try store.readResource(reference) }
    func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot { try store.readResourceTarget(lookup) }
    func listResources(limit: Int, after: ObjectID?) throws -> ResourcePage { try store.listResources(limit: limit, after: after) }
    func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot> { try store.commitResource(request) }
    func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? { try store.resolveResource(reference) }
}

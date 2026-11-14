import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreOCRSessionTests {
    @Test func completeMultiSourceCommandPersistsPagesCorrectionsAndReopensWithoutExecutingRecognizedText() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        _ = try await fixture.importFile(try fixture.file("first.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["FIRST MANAGED IMAGE"]))), name: "Image")
        _ = try await fixture.importFile(try fixture.file("pages.pdf", CoreOCRAdapterFixture.pdf(
            [["FIRST PDF PAGE"], ["SECOND PDF PAGE"]])), name: "PDF")
        let command = "/ocr recognize \"Image\" \"PDF\""
        #expect(!fixture.command(command))
        #expect(fixture.task.session.commandDraft == command && ocr.isBusy)
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let saved = try #require(ocr.activeJob)
        #expect(saved.isComplete && !saved.isStopped && saved.pages.count == 3)
        #expect(saved.pages.map { $0.input.page } == [1, 1, 2])
        #expect(saved.pages[0].text?.contains("FIRST MANAGED IMAGE") == true)
        #expect(saved.pages[1].text?.contains("FIRST PDF PAGE") == true && saved.pages[2].text?.contains("SECOND PDF PAGE") == true)
        #expect(fixture.task.session.commandDraft.isEmpty)
        let draft = try ocr.draft(job: saved.definition.reference, ordinal: 0)
        draft.text = "/task create OCR text must remain data"
        #expect(!fixture.workspace.invokeOCR(.revise, input: .init(job: saved.definition.reference, ordinal: 0)))
        draft.text += " later correction"
        await ocr.work?.value
        #expect(ocr.activeJob?.pages[0].editedText == "/task create OCR text must remain data")
        #expect(draft.text.hasSuffix("later correction") && draft.isDirty)
        #expect(try fixture.task.store.listTasks(limit: 100, after: nil).items.isEmpty)
        try ocr.discard(job: saved.definition.reference, ordinal: 0)
        #expect(fixture.workspace.prepareToClose())
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let restored = CoreOCRSession(port: reopened, resources: reopened, library: fixture.task.library, commandBuffer: .init())
        try restored.showResults(source: saved.definition.pages[0].source); await restored.work?.value
        #expect(restored.listed == [saved.definition.reference])
        try restored.open(saved.definition.reference); await restored.work?.value
        #expect(restored.activeJob?.isComplete == true && restored.activeJob?.pages[0].editedText == "/task create OCR text must remain data")
        #expect(restored.activeJob?.pages[0].result?.text.contains("FIRST MANAGED IMAGE") == true)
    }

    @Test func invalidLaterPageKeepsEarlierRealResultAndNeverFallsBackToAnotherPDFPage() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        _ = try await fixture.importFile(try fixture.file("two.pdf", CoreOCRAdapterFixture.pdf([["OWN FIRST"], ["OWN SECOND"]])), name: "PDF")
        #expect(!fixture.command("/ocr recognize \"PDF\" --pages 1,3"))
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let value = try #require(ocr.activeJob)
        #expect(value.isStopped && !value.isComplete && value.pages[0].result?.isSuccess == true)
        #expect(value.pages[0].text?.contains("OWN FIRST") == true)
        #expect(value.pages[1].input.page == 3 && value.pages[1].result?.state == .failed(.invalidPage))
        let first = value.pages[0]
        try ocr.resume(value.definition.reference); await ocr.work?.value
        #expect(ocr.activeJob?.pages[0] == first && ocr.activeJob?.pages[1].attempts.count == 2)
        #expect(ocr.activeJob?.pages[1].result?.state == .failed(.invalidPage))
    }

    @Test func explicitCancellationPersistsStoppedPageAndResumeSkipsAlreadyFinishedPages() async throws {
        var controlled: CoreOCRResourceBarrierPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrResources: { store in
            let port = CoreOCRResourceBarrierPort(store); controlled = port; return port
        }); defer { controlled?.release(); fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let source = try await fixture.importFile(try fixture.file("cancel.pdf", CoreOCRAdapterFixture.pdf(
            [["KEEP FIRST RESULT"], ["RESUME SECOND PAGE"]])), name: "PDF")
        let barrier = port.holdOpen(number: 3)
        try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration())
        try await barrier.wait()
        #expect(ocr.canCancel && ocr.cancel())
        port.release(); await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let stopped = try #require(ocr.activeJob)
        #expect(stopped.isStopped && !stopped.isComplete && stopped.pages[0].result?.isSuccess == true)
        #expect(stopped.pages[1].result?.state == .failed(.cancelled) && ocr.messageKey == "ocr.cancelled")
        let first = stopped.pages[0]
        try ocr.resume(stopped.definition.reference); await ocr.work?.value
        #expect(ocr.activeJob?.isComplete == true && ocr.activeJob?.pages[0] == first)
        #expect(ocr.activeJob?.pages[1].attempts.count == 2)
    }

    @Test func unknownPageSaveRetainsOriginalRequestAndRecoveryDoesNotRecognizeOrAppendAgain() async throws {
        var controlled: CoreOCRReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        _ = try await fixture.importFile(try fixture.file("unknown.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["ORIGINAL PAGE RESULT"]))), name: "Image")
        port.loseNextPageReply = true
        let command = "/ocr recognize \"Image\""
        #expect(!fixture.command(command))
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let reference = try #require(ocr.pendingJobs.first), pending = try #require(ocr.pending[reference])
        #expect(ocr.messageKey == "ocr.uncertain" && fixture.task.session.commandDraft == command)
        #expect(!ocr.prepareToClose())
        fixture.task.session.commandDraft = "new command draft"
        try ocr.recover(reference, retry: true); await ocr.work?.value
        #expect(ocr.pendingJobs.isEmpty && ocr.activeJob?.isComplete == true)
        #expect(fixture.task.session.commandDraft == "new command draft")
        #expect(port.requests.count == 2 && port.requests.last == pending.request)
        #expect(ocr.activeJob?.pages[0].attempts.count == 1)
    }
    @Test func correctionAcknowledgementPreservesAUserWhoTypedBackToTheOriginalBaseline() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        let source = try await fixture.importFile(try fixture.file("baseline.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["BASELINE TEXT"]))), name: "Baseline")
        try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration()); await ocr.work?.value
        let job = try #require(ocr.activeJob), draft = try ocr.draft(job: job.definition.reference, ordinal: 0)
        let original = draft.text
        draft.text = "submitted correction"
        try ocr.saveCorrection(job: job.definition.reference, ordinal: 0)
        draft.text = original
        #expect(!draft.isDirty)
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        #expect(try ocr.draft(job: job.definition.reference, ordinal: 0) === draft)
        #expect(draft.text == original && draft.baseline == "submitted correction" && draft.isDirty)
        #expect(ocr.activeJob?.pages[0].editedText == "submitted correction")
    }

    @Test func resumeInstallsACompleteSnapshotWrittenByAnotherRealConnection() async throws {
        var controlled: CoreOCRResourceBarrierPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrResources: { store in
            let port = CoreOCRResourceBarrierPort(store); controlled = port; return port
        }); defer { controlled?.release(); fixture.close() }
        let ocr = try #require(fixture.ocr), resourcePort = try #require(controlled)
        let source = try await fixture.importFile(try fixture.file("external.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["EXTERNAL COMPLETION"]))), name: "External")
        let barrier = resourcePort.holdOpen(number: 2)
        try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration())
        try await barrier.wait(); #expect(ocr.cancel()); resourcePort.release(); await ocr.work?.value
        await fixture.workspace.resourcePreviewWork?.value
        let stopped = try #require(ocr.activeJob)
        #expect(!stopped.isComplete && stopped.isStopped)
        let otherStore = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? otherStore.close() }
        let other = CoreOCRSession(port: otherStore, resources: otherStore, library: fixture.task.library, commandBuffer: .init())
        try other.resume(stopped.definition.reference); await other.work?.value
        #expect(try otherStore.readOCRJob(stopped.definition.reference)?.isComplete == true)
        #expect(ocr.activeJob?.isComplete == false)
        try ocr.resume(stopped.definition.reference); await ocr.work?.value
        #expect(ocr.activeJob?.isComplete == true && ocr.activeJob?.pages[0].text?.contains("EXTERNAL COMPLETION") == true)
        #expect(ocr.messageKey == "ocr.complete")
    }

    @Test func failedSourceSwitchClearsThePriorListAndNeverReusesItsCursor() async throws {
        var controlled: CoreOCRReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let a = try await fixture.importFile(try fixture.file("scope-a.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["SOURCE A"]))), name: "Source A")
        let b = try await fixture.importFile(try fixture.file("scope-b.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["SOURCE B"]))), name: "Source B")
        for _ in 0..<2 { try ocr.start(sources: [a.content.reference], configuration: CoreOCRAction.configuration()); await ocr.work?.value }
        port.listPageSize = 1
        try ocr.showResults(source: a.content.reference); await ocr.work?.value
        #expect(ocr.listed.count == 1 && ocr.next != nil)
        port.failListSource = b.content.reference
        try ocr.showResults(source: b.content.reference); await ocr.work?.value
        #expect(ocr.visibleSource == b.content.reference && ocr.listed.isEmpty && ocr.next == nil)
        #expect(throws: CoreOCRSessionError.invalidInput) { try ocr.showResults(source: b.content.reference, more: true) }
        #expect(port.listQueries.last?.0 == b.content.reference && port.listQueries.last?.1 == nil)
        try ocr.showResults(source: a.content.reference); await ocr.work?.value
        #expect(!ocr.listed.isEmpty && ocr.next != nil)
        port.failNextCreate = true
        try ocr.start(sources: [b.content.reference], configuration: CoreOCRAction.configuration()); await ocr.work?.value
        await fixture.workspace.resourcePreviewWork?.value
        #expect(ocr.visibleSource == b.content.reference && ocr.listed.isEmpty && ocr.next == nil)
    }

    @Test func unknownResumeKeepsItsFrozenProjectionAfterAnotherConnectionCompletesTheJob() async throws {
        var resourcePort: CoreOCRResourceBarrierPort?, replyPort: CoreOCRReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); replyPort = port; return port
        }, ocrResources: { store in
            let port = CoreOCRResourceBarrierPort(store); resourcePort = port; return port
        }); defer { resourcePort?.release(); fixture.close() }
        let ocr = try #require(fixture.ocr), resources = try #require(resourcePort), replies = try #require(replyPort)
        let source = try await fixture.importFile(try fixture.file("resume-unknown.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["RESUME ORIGINAL SOURCE"]))), name: "Resume source")
        let barrier = resources.holdOpen(number: 2)
        try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration())
        try await barrier.wait(); #expect(ocr.cancel()); resources.release(); await ocr.work?.value
        await fixture.workspace.resourcePreviewWork?.value
        let reference = try #require(ocr.selected)
        replies.loseNextResumeReply = true
        try ocr.resume(reference); await ocr.work?.value
        let projection = try #require(ocr.pendingProjection(reference))
        #expect(projection.source == source.content.reference && projection.page == 1 && projection.operationKey == "ocr.pending.resume")
        let otherStore = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? otherStore.close() }
        let other = CoreOCRSession(port: otherStore, resources: otherStore, library: fixture.task.library, commandBuffer: .init())
        try other.resume(reference); await other.work?.value
        #expect(try otherStore.readOCRJob(reference)?.isComplete == true)
        try ocr.open(reference); await ocr.work?.value
        #expect(ocr.activeJob?.isComplete == true && ocr.pendingProjection(reference) == projection)
        #expect(!ocr.prepareToClose())
        try ocr.recover(reference, retry: false); await ocr.work?.value
        #expect(ocr.pending[reference] == nil && ocr.activeJob?.isComplete == true)
    }

    @Test func moreRejectsAnotherSourceAndAnOldRenderedListBeforeChangingCurrentState() async throws {
        var controlled: CoreOCRReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let a = try await fixture.importFile(try fixture.file("more-a.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["MORE A"]))), name: "More A")
        let b = try await fixture.importFile(try fixture.file("more-b.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["MORE B"]))), name: "More B")
        for source in [a, a, b, b] {
            try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration()); await ocr.work?.value
        }
        port.listPageSize = 1
        try ocr.showResults(source: a.content.reference); await ocr.work?.value
        let oldSource = try #require(ocr.listSource)
        try ocr.showResults(source: b.content.reference); await ocr.work?.value
        await fixture.workspace.resourcePreviewWork?.value
        let current = ocr.listSource, listed = ocr.listed, count = port.listQueries.count
        #expect(throws: CoreOCRSessionError.invalidInput) { try ocr.showResults(source: a.content.reference, more: true) }
        #expect(!fixture.workspace.invokeOCR(.more, input: .init(sources: [oldSource.source], listSource: oldSource)))
        #expect(ocr.listSource == current && ocr.listed == listed && port.listQueries.count == count)
        #expect(!fixture.command("/ocr more"))
        await ocr.work?.value
        #expect(ocr.visibleSource == b.content.reference && ocr.listed.count == 2)
    }

    @Test func twoUnknownJobsHaveDistinctFrozenSourcePageAndOperationProjections() async throws {
        var controlled: CoreOCRReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let a = try await fixture.importFile(try fixture.file("unknown-a.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["UNKNOWN A"]))), name: "Unknown A")
        let b = try await fixture.importFile(try fixture.file("unknown-b.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["UNKNOWN B"]))), name: "Unknown B")
        for source in [a, b] {
            port.loseNextPageReply = true
            try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration()); await ocr.work?.value
        }
        await fixture.workspace.resourcePreviewWork?.value
        #expect(ocr.pendingJobs.count == 2)
        let left = try #require(ocr.visiblePending(source: a.content.reference).first)
        let right = try #require(ocr.visiblePending(source: b.content.reference).first)
        #expect(left.job != right.job && left.request != right.request && left.operationLabel != right.operationLabel)
        #expect(left.source == a.content.reference && right.source == b.content.reference && left.page == 1 && right.page == 1)
        #expect(left.operationKey == "ocr.pending.result" && right.operationKey == "ocr.pending.result")
        fixture.task.session.commandDraft = "unrelated later input"
        try ocr.recover(left.job, retry: false); await ocr.work?.value
        #expect(fixture.task.session.commandDraft == "unrelated later input")
        #expect(ocr.visiblePending(source: a.content.reference).isEmpty && ocr.visiblePending(source: b.content.reference) == [right])
    }

}

final class CoreOCRResourceBarrierPort: ResourcePersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var opens = 0
    private var holdNumber: Int?
    private var barrier: CoreSearchBarrier?
    init(_ store: TemporaryTaskStore) { self.store = store }
    func holdOpen(number: Int) -> CoreSearchBarrier {
        lock.lock(); defer { lock.unlock() }; holdNumber = number
        let value = CoreSearchBarrier(); barrier = value; return value
    }
    func release() { lock.lock(); let value = barrier; lock.unlock(); value?.release() }
    func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead {
        lock.lock(); opens += 1; let value = opens == holdNumber ? barrier : nil; lock.unlock()
        let read = try store.openResourceVersion(reference); value?.pause(); return read
    }
    func openResource(_ reference: ContentReference) throws -> ResourceRead { try store.openResource(reference) }
    func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot? { try store.readResource(reference) }
    func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot { try store.readResourceTarget(lookup) }
    func listResources(limit: Int, after: ObjectID?) throws -> ResourcePage { try store.listResources(limit: limit, after: after) }
    func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot> { try store.commitResource(request) }
    func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? { try store.resolveResource(reference) }
}

final class CoreOCRReplyFaultPort: OCRPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var losePage = false
    private var loseResume = false
    private var loseBinding = false
    private var skipBinding = false
    private var failCreate = false
    private var failedListSource: ContentVersionRef?
    private var pageSize = 50
    private var queryLog: [(ContentVersionRef, InvocationID?)] = []
    var loseNextPageReply: Bool { get { lock.lock(); defer { lock.unlock() }; return losePage } set { lock.lock(); losePage = newValue; lock.unlock() } }
    var loseNextResumeReply: Bool {
        get { lock.lock(); defer { lock.unlock() }; return loseResume }
        set { lock.lock(); loseResume = newValue; lock.unlock() }
    }
    var loseNextBindingReply: Bool {
        get { lock.lock(); defer { lock.unlock() }; return loseBinding }
        set { lock.lock(); loseBinding = newValue; lock.unlock() }
    }
    var skipNextBindingWrite: Bool {
        get { lock.lock(); defer { lock.unlock() }; return skipBinding }
        set { lock.lock(); skipBinding = newValue; lock.unlock() }
    }
    var failNextCreate: Bool { get { lock.lock(); defer { lock.unlock() }; return failCreate } set { lock.lock(); failCreate = newValue; lock.unlock() } }
    var failListSource: ContentVersionRef? {
        get { lock.lock(); defer { lock.unlock() }; return failedListSource }
        set { lock.lock(); failedListSource = newValue; lock.unlock() }
    }
    var listPageSize: Int { get { lock.lock(); defer { lock.unlock() }; return pageSize } set { lock.lock(); pageSize = newValue; lock.unlock() } }
    var listQueries: [(ContentVersionRef, InvocationID?)] { lock.lock(); defer { lock.unlock() }; return queryLog }
    private var recorded: [LocalOCRRequest] = []
    var requests: [LocalOCRRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func readOCRJob(_ reference: OCRJobRef) throws -> OCRJobSnapshot? { try store.readOCRJob(reference) }
    func listOCRJobs(source: ContentVersionRef, limit: Int, after: InvocationID?) throws -> OCRJobPage {
        lock.lock(); queryLog.append((source, after)); let failed = source == failedListSource, count = min(limit, pageSize); lock.unlock()
        if failed { throw CoreOCRSessionError.invalidInput }
        return try store.listOCRJobs(source: source, limit: count, after: after)
    }
    func resolveOCR(_ reference: CommitRequestRef) throws -> CommitOutcome<OCRJobSnapshot>? { try store.resolveOCR(reference) }
    func commitOCR(_ request: LocalOCRRequest) throws -> CommitOutcome<OCRJobSnapshot> {
        lock.lock(); recorded.append(request)
        if case .create = request.mutation, failCreate {
            failCreate = false; lock.unlock(); throw CoreOCRSessionError.pending
        }
        if case .edit(let edit) = request.mutation, case .bindTarget = edit.edit, skipBinding {
            skipBinding = false; loseBinding = false; lock.unlock(); throw CoreOCRSessionError.pending
        }
        let lose: Bool
        if case .edit(let edit) = request.mutation, case .recordPage = edit.edit, losePage {
            lose = true; losePage = false
        } else if case .edit(let edit) = request.mutation, case .resume = edit.edit, loseResume {
            lose = true; loseResume = false
        } else if case .edit(let edit) = request.mutation, case .bindTarget = edit.edit, loseBinding {
            lose = true; loseBinding = false
        } else { lose = false }
        lock.unlock()
        let value = try store.commitOCR(request)
        if lose { throw CoreOCRSessionError.pending }; return value
    }
}

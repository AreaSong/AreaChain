import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreOCRRecoveryBoundaryTests {
    @Test func unknownUnwrittenCreateCanResolveWrongKindRejectionWithoutReadingAMissingJobOrClearingInput() async throws {
        var controlled: CoreOCRReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        _ = try await fixture.importFile(try fixture.file("unknown-create.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["VALID UNKNOWN CREATE SOURCE"]))), name: "Unknown create")
        // 真实来源准备成功后，仅故障wrapper使create投递前结果未知；下方先证明没有OCR job或回执。
        port.failNextCreate = true
        let command = "/ocr recognize \"Unknown create\""
        #expect(!fixture.command(command))
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let job = try #require(ocr.pendingJobs.first), pending = try #require(ocr.pending[job])
        guard case .create = pending.request.mutation else { Issue.record("前置条件必须是未落库create"); return }
        #expect(try fixture.task.store.readOCRJob(job) == nil)
        #expect(try fixture.task.store.resolveOCR(pending.request.reference) == nil)
        #expect(ocr.messageKey == "ocr.uncertain" && !ocr.prepareToClose())
        #expect(fixture.task.session.commandDraft == command)

        let object = ObjectRef(library: fixture.task.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Other kind owns request", kind: .oneTime)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh())
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [.init(id: .fresh(), content: .paragraph("real competing task"))])
        let task = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: document)
        let claimed = try fixture.task.store.commit(.init(reference: pending.request.reference, mutation: .create(task)))
        guard case .committed = claimed else { Issue.record("必须由真实其它kind成功占用同一全局请求"); return }
        let rejected = try fixture.task.store.resolveOCR(pending.request.reference)
        #expect(rejected == .rejected(.requestIdentityMismatch))
        #expect(try fixture.task.store.readOCRJob(job) == nil)

        fixture.task.session.commandDraft = "unique later input"
        await fixture.workspace.search?.pendingOperation?.value
        try ocr.recover(job, retry: true); await ocr.work?.value
        #expect(ocr.pending[job] == nil && ocr.pendingJobs.isEmpty && ocr.pendingProjection(job) == nil)
        #expect(ocr.activeJob == nil && ocr.messageKey == "core.tasks.conflict")
        #expect(fixture.task.session.commandDraft == "unique later input" && ocr.prepareToClose())
        #expect(port.requests == [pending.request])
        #expect(try fixture.task.store.readOCRJob(job) == nil)
        #expect(try fixture.task.store.readTask(occurrence.reference) == task)
    }

    @Test(arguments: [false, true])
    func dirtyCorrectionKeepsItsOriginalCASAfterExternalPageOrOnlyJobRevisionChangesAndBothRefreshEntrypoints(
        revisionOnly: Bool
    ) async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        _ = try await fixture.importFile(try fixture.file("old-cas.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["ORIGINAL OCR BASELINE A"]))), name: "CAS source")
        #expect(!fixture.command("/ocr recognize \"CAS source\""))
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let original = try #require(ocr.activeJob)
        try #require(original.isComplete)
        let raw = try #require(original.pages[0].text), draft = try ocr.draft(job: original.definition.reference, ordinal: 0)
        let baselineRevision = draft.baselineRevision
        draft.text = "local dirty B e\u{301}"
        #expect(draft.isDirty && draft.hasUnacknowledgedInput)
        let other = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? other.close() }
        if revisionOnly {
            // 合法的目标意图绑定推进job修订而不改页文本；不使用SQL伪造revision或实际创建目标记录。
            let metadata = try RecordMetadata(reference: .init(object: .init(library: fixture.task.library, object: .fresh()), revision: .fresh()),
                title: "Bound only", day: .init(year: 2026, month: 11, day: 14), createdAt: original.definition.createdAt,
                modifiedAt: original.definition.createdAt)
            let target = try OCRRecordPreparation.newRecord(job: original,
                request: .init(library: fixture.task.library, invocation: .fresh(), request: .fresh()), metadata: metadata,
                documentRevision: .fresh(), sectionTitles: original.pages.map { "Source page \($0.input.page)" })
            let request = LocalOCRRequest(reference: .init(library: fixture.task.library, invocation: .fresh(), request: .fresh()),
                mutation: .edit(.init(reference: original.definition.reference, expectedRevision: original.revision,
                    newRevision: .fresh(), edit: .bindTarget(.record(target)))))
            let result = try other.commitOCR(request)
            guard case .committed = result else { Issue.record("真实job修订变更必须先成功"); return }
            #expect(try other.readRecord(metadata.reference.object) == nil)
        } else {
            let remote = CoreOCRSession(port: other, resources: other, library: fixture.task.library, commandBuffer: .init())
            try remote.open(original.definition.reference); await remote.work?.value
            try remote.saveCorrection(job: original.definition.reference, ordinal: 0, text: "external C")
            await remote.work?.value
            #expect(remote.pendingJobs.isEmpty)
        }
        let external = try #require(try other.readOCRJob(original.definition.reference))
        #expect(external.revision != original.revision)
        #expect(external.pages[0].text == (revisionOnly ? raw : "external C"))
        if revisionOnly { #expect(external.pages[0] == original.pages[0]) }

        try ocr.open(original.definition.reference); await ocr.work?.value
        #expect(ocr.activeJob?.revision == external.revision)
        #expect(try ocr.draft(job: original.definition.reference, ordinal: 0) === draft)
        #expect(draft.text == "local dirty B e\u{301}" && draft.baseline == raw && draft.baselineRevision == baselineRevision)
        try ocr.showResults(source: original.definition.pages[0].source); await ocr.work?.value
        #expect(ocr.listed.contains(original.definition.reference))
        #expect(try ocr.draft(job: original.definition.reference, ordinal: 0) === draft)
        #expect(draft.baselineRevision == original.revision && draft.isDirty)
        #expect(throws: CoreOCRSessionError.rejected) { try ocr.saveCorrection(job: original.definition.reference, ordinal: 0) }
        #expect(!fixture.workspace.invokeOCR(.revise, input: .init(job: original.definition.reference, ordinal: 0)))
        #expect(draft.text == "local dirty B e\u{301}" && draft.baselineRevision == baselineRevision && draft.isDirty)
        #expect(ocr.pending[original.definition.reference] == nil)
        #expect(try other.readOCRJob(original.definition.reference) == external)
        #expect(!ocr.prepareToClose())
    }
}

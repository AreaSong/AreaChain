import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreOCROutputTests {
    @Test func explicitMergedRecordBindsTheCompleteRequestBeforeCommittingOneStructuredTarget() async throws {
        var controlled: CoreOCROutputRecordPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, outputRecords: { store in
            let port = CoreOCROutputRecordPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), records = try #require(controlled)
        let image = try await fixture.importFile(try fixture.file("output-image.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["OWN IMAGE OUTPUT"]))), name: "Image")
        let pdf = try await fixture.importFile(try fixture.file("output-pages.pdf", CoreOCRAdapterFixture.pdf(
            [["OWN FIRST PDF"], ["OWN SECOND PDF"]])), name: "PDF")
        try ocr.start(sources: [image.content.reference, pdf.content.reference], configuration: CoreOCRAction.configuration())
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let before = try #require(ocr.activeJob)
        #expect(before.isComplete && before.pages.count == 3)
        records.expectedJob = before.definition.reference
        #expect(!fixture.command("/ocr new-record @current --title \"Merged result\""))
        await ocr.work?.value
        let saved = try fixture.task.store.listRecords(limit: 100, after: nil).items
        #expect(saved.count == 1 && saved.first?.metadata.title == "Merged result" && records.bindingWasPresent)
        let target = try #require(saved.first)
        let references = target.document.blocks.compactMap { block -> ContentReference? in
            if case .reference(_, let relation) = block.content { return relation.target }; return nil
        }
        #expect(references == before.pages.map { .fixed($0.input.source) })
        #expect(target.document.blocks.filter { if case .heading = $0.content { return true }; return false }.count == 3)
        let binding = try #require(ocr.activeJob?.bindings.first)
        let prepared = try #require(records.requests.first)
        #expect(binding.sourceRevision == before.revision && binding.request == .record(prepared))
        #expect(fixture.task.session.commandDraft.isEmpty)
    }

    @Test func unknownAppendUsesTheOriginalBoundPayloadAfterLaterCorrectionAndNormalReopen() async throws {
        var controlled: CoreOCROutputRecordPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, outputRecords: { store in
            let port = CoreOCROutputRecordPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), port = try #require(controlled)
        let job = try await recognize(fixture, text: "ORIGINAL APPEND TEXT", name: "Append source")
        #expect(fixture.command("/record create --title \"Existing\""))
        let target = try fixture.records.readTarget(.name("Existing"))
        port.expectedJob = job.definition.reference; port.loseNextReply = true
        #expect(!fixture.workspace.invokeOCROutput(.appendRecord, input: .init(job: job.definition.reference, record: target,
            expectedJob: job.definition.reference)))
        await ocr.work?.value
        let original = try #require(ocr.activeJob?.bindings.first), request = original.request.reference
        #expect(ocr.outputs?.states[request] == .uncertain && port.bindingWasPresent)
        let saved = try fixture.records.readTarget(.name("Existing"))
        let blocks = saved.document.blocks
        let draft = try ocr.draft(job: job.definition.reference, ordinal: 0)
        draft.text = "LATER CORRECTED TEXT"
        try ocr.saveCorrection(job: job.definition.reference, ordinal: 0); await ocr.work?.value
        #expect(ocr.activeJob?.bindings.first == original)
        #expect(ocr.activeJob?.pages[0].text == "LATER CORRECTED TEXT")
        #expect(!fixture.workspace.invokeOCROutput(.appendRecord, input: .init(job: job.definition.reference, record: target)))
        #expect(port.requests.count == 1)
        #expect(ocr.outputs?.states[request] == .uncertain)
        #expect(ocr.pendingJobs.isEmpty)
        fixture.task.session.commandDraft = ""
        await fixture.workspace.search?.pendingOperation?.value
        #expect(fixture.workspace.prepareToClose())
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let restored = CoreOCRSession(port: reopened, resources: reopened, library: fixture.task.library, commandBuffer: .init(),
            outputs: CoreOCROutputs(tasks: reopened, records: reopened))
        try restored.showResults(source: job.definition.pages[0].source); await restored.work?.value
        let discovered = try #require(restored.listed.first)
        #expect(discovered == job.definition.reference)
        try restored.open(discovered); await restored.work?.value
        #expect(restored.activeJob?.bindings.first == original)
        #expect(restored.outputs?.states[request] == nil && restored.outputs?.message(for: request) == "ocr.output.unverified")
        try restored.recoverOutput(job: job.definition.reference, request: request, retry: true); await restored.work?.value
        let afterReopen = try reopened.readRecordTarget(.name("Existing"))
        #expect(afterReopen.document.blocks == blocks)
        #expect(restored.outputs?.states[request] == .completed(target.metadata.reference.object))
        #expect(restored.messageKey == "ocr.output.saved")
        try restored.recoverOutput(job: discovered, request: request, retry: true); await restored.work?.value
        let afterSecondRecovery = try reopened.readRecordTarget(.name("Existing"))
        #expect(afterSecondRecovery.document.blocks == blocks)
    }

    @Test func targetCASAndSameObjectDirtyRulesRejectInsteadOfReplacingExistingContent() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), job = try await recognize(fixture, text: "APPEND CANDIDATE", name: "CAS source")
        #expect(fixture.command("/record create --title \"Target\""))
        let old = try fixture.records.readTarget(.name("Target"))
        #expect(fixture.records.open(old.metadata.reference.object))
        fixture.records.activeDraft?.title = "unique dirty title"
        #expect(!fixture.command("/ocr append-record @current --target \"Target\""))
        #expect(ocr.activeJob?.bindings.isEmpty == true)
        #expect(fixture.records.discard(old.metadata.reference.object))
        let target = try CoreOCRTargetPreparation.prepare(.appendRecord, job: job, title: nil, task: nil, record: old, sectionTitles: ["Source page 1"])
        #expect(fixture.command("/record edit \"Target\" --title \"Changed elsewhere\""))
        try ocr.submitOutput(job: job.definition.reference, target: target); await ocr.work?.value
        #expect(ocr.outputs?.states[target.reference] == .rejected)
        let actualTarget = try fixture.records.readTarget(.name("Changed elsewhere"))
        #expect(actualTarget.document.blocks == old.document.blocks)
        #expect(ocr.activeJob?.bindings.first?.request == target)
    }

    @Test func explicitTaskTitleIsRequiredAndAppendReusesTheFrozenTaskDoubleCAS() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        _ = try await recognize(fixture, text: "TASK SOURCE TEXT", name: "Task source")
        #expect(!fixture.command("/ocr new-task @current"))
        let absentTasks = try fixture.task.store.listTasks(limit: 100, after: nil).items
        #expect(absentTasks.isEmpty)
        #expect(!fixture.command("/ocr new-task @current --title \"Explicit task title\""))
        await ocr.work?.value
        let task = try fixture.task.store.readTarget(.name("Explicit task title"))
        #expect(task.document.blocks.contains {
            if case .reference(_, let relation) = $0.content { return relation.target.object == ocr.activeJob?.pages[0].input.source.object }
            return false
        })
        let prioritize = try CoreTaskRequests.mutation(.priority, fields: ["priority": "p3"], item: task, library: fixture.task.library)
        let priorityRequest = LocalTaskRequest(reference: fixture.task.request(), mutation: prioritize)
        guard case .committed = try fixture.task.store.commit(priorityRequest) else { Issue.record("Expected priority to persist"); return }
        let before = task.document.blocks.count
        #expect(!fixture.command("/ocr append-task @current --target \"Explicit task title\""))
        await ocr.work?.value
        let appendedTask = try fixture.task.store.readTarget(.name("Explicit task title"))
        #expect(appendedTask.document.blocks.count > before)
        #expect(appendedTask.definition.priority == .urgent)
    }

    @Test(arguments: [false, true])
    func unknownBindingMustBeConfirmedBeforeAnyTargetWrite(bindingWasStored: Bool) async throws {
        var replies: CoreOCRReplyFaultPort?, controlled: CoreOCROutputRecordPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); replies = port; return port
        }, outputRecords: { store in
            let port = CoreOCROutputRecordPort(store); controlled = port; return port
        }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        let reply = try #require(replies)
        let targetPort = try #require(controlled)
        let initial = try await recognize(fixture, text: "BOUND ORIGINAL TEXT", name: "Bound source")
        targetPort.expectedJob = initial.definition.reference
        reply.loseNextBindingReply = true; reply.skipNextBindingWrite = !bindingWasStored
        #expect(!fixture.command("/ocr new-record @current --title \"Bound target\""))
        await ocr.work?.value
        let pending = try #require(ocr.pending[initial.definition.reference])
        guard case .edit(let change) = pending.request.mutation, case .bindTarget(let frozen) = change.edit else {
            Issue.record("missing immutable binding request"); return
        }
        #expect(targetPort.requests.isEmpty)
        try ocr.recover(initial.definition.reference, retry: false); await ocr.work?.value
        if !bindingWasStored {
            #expect(ocr.pending[initial.definition.reference]?.request == pending.request)
            #expect(throws: CoreOCRSessionError.pending) {
                try ocr.recoverOutput(job: initial.definition.reference, request: frozen.reference, retry: true)
            }
            #expect(targetPort.requests.isEmpty)
            try ocr.recover(initial.definition.reference, retry: true); await ocr.work?.value
        }
        let binding = try #require(ocr.activeJob?.bindings.first)
        #expect(binding.request == frozen && binding.sourceRevision == initial.revision && targetPort.requests.isEmpty)
        let draft = try ocr.draft(job: initial.definition.reference, ordinal: 0)
        draft.text = "LATER CORRECTION MUST NOT REBUILD THE REQUEST"
        try ocr.saveCorrection(job: initial.definition.reference, ordinal: 0); await ocr.work?.value
        fixture.task.session.commandDraft = "unrelated later input"
        try ocr.recoverOutput(job: initial.definition.reference, request: frozen.reference, retry: true); await ocr.work?.value
        #expect(targetPort.requests.count == 1 && targetPort.bindingWasPresent)
        #expect(fixture.task.session.commandDraft == "unrelated later input")
        #expect(ocr.activeJob?.bindings.first == binding)
        let targets = try fixture.task.store.listRecords(limit: 100, after: nil).items
        let saved = try #require(targets.first)
        let text = saved.document.blocks.compactMap { block -> String? in
            if case .paragraph(let text) = block.content { return text }; return nil
        }.joined(separator: "\n")
        #expect(targets.count == 1 && text.contains("BOUND ORIGINAL TEXT") && !text.contains("LATER CORRECTION"))
        try ocr.recoverOutput(job: initial.definition.reference, request: frozen.reference, retry: true); await ocr.work?.value
        #expect(targetPort.requests.count == 1)
    }

    @Test(arguments: ["record", "task"], [false, true])
    func appendSynchronizesOnlyTheStillCleanOwnedEditor(owner: String, lateDirty: Bool) async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        _ = try await recognize(fixture, text: "APPEND OWNED EDITOR", name: "Editor source")
        if owner == "record" {
            #expect(fixture.command("/record create --title \"Editor target\""))
            let before = try fixture.records.readTarget(.name("Editor target"))
            #expect(fixture.records.open(before.metadata.reference.object))
            let draft = try #require(fixture.records.activeDraft)
            #expect(!fixture.workspace.invokeOCROutput(.appendRecord, input: .init(record: before)))
            if lateDirty { draft.title = "later local title" }
            await ocr.work?.value
            let actual = try fixture.task.store.readRecordTarget(.reference(before.metadata.reference.object))
            let displayed = try #require(fixture.records.activeDraft)
            #expect(actual.document.blocks.count > before.document.blocks.count)
            if lateDirty { #expect(displayed === draft && displayed.title == "later local title" && displayed.baseline == before) }
            else { #expect(displayed.baseline == actual && !displayed.isDirty) }
        } else {
            let before = try fixture.task.seed("Editor target")
            fixture.task.session.beginEditing(before)
            let draft = try #require(fixture.task.session.activeEditDraft)
            #expect(!fixture.workspace.invokeOCROutput(.appendTask, input: .init(task: before)))
            if lateDirty { draft.title = "later local title" }
            await ocr.work?.value
            let actual = try fixture.task.store.readTarget(.occurrence(before.occurrence.reference))
            let displayed = try #require(fixture.task.session.activeEditDraft)
            #expect(actual.document.blocks.count > before.document.blocks.count)
            if lateDirty { #expect(displayed === draft && displayed.title == "later local title" && displayed.baseline == before) }
            else { #expect(displayed.baseline == actual && !displayed.isDirty) }
        }
    }

    @Test(arguments: ["record", "task"])
    func historicalOutputReceiptCannotDowngradeACurrentCleanEditor(owner: String) async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), job = try await recognize(fixture, text: "OLDER OUTPUT", name: "History source")
        if owner == "record" {
            #expect(fixture.command("/record create --title \"History target\""))
            let record = try fixture.records.readTarget(.name("History target"))
            #expect(fixture.records.open(record.metadata.reference.object))
            #expect(!fixture.workspace.invokeOCROutput(.appendRecord, input: .init(record: record)))
        } else {
            let task = try fixture.task.seed("History target"); fixture.task.session.beginEditing(task)
            #expect(!fixture.workspace.invokeOCROutput(.appendTask, input: .init(task: task)))
        }
        await ocr.work?.value
        let binding = try #require(ocr.activeJob?.bindings.first)
        #expect(fixture.command("/content block-add \"History target\" --owner \(owner) --text \"MANUAL R2\""))
        let before: ContentDocument
        if owner == "record" { before = try #require(fixture.records.activeDraft).baseline.document }
        else { before = try #require(fixture.task.session.activeEditDraft).baseline.document }
        try ocr.recoverOutput(job: job.definition.reference, request: binding.request.reference, retry: false)
        await ocr.work?.value
        let after: ContentDocument
        if owner == "record" { after = try #require(fixture.records.activeDraft).baseline.document }
        else { after = try #require(fixture.task.session.activeEditDraft).baseline.document }
        #expect(after == before)
        let targetObject = binding.request.coreTargetObject
        #expect(ocr.outputs?.states[binding.request.reference] == .completed(targetObject))
        #expect(ocr.outputs?.refreshFailures.contains(binding.request.reference) == false && ocr.messageKey == "ocr.output.saved")
    }

    @Test func requestUUIDAloneRejectsDifferentInvocationBindingsAndFullIdentityResolvesTheChosenOne() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true); defer { fixture.close() }
        let ocr = try #require(fixture.ocr), original = try await recognize(fixture, text: "SAME REQUEST ID", name: "Identity source")
        let shared = CommitRequestID.fresh()
        for index in 0..<2 {
            let job = try #require(ocr.activeJob)
            let prepared = try CoreOCRTargetPreparation.prepare(.newRecord, job: job, title: "Target \(index)", task: nil, record: nil,
                sectionTitles: ["Source page 1"])
            guard case .record(let record) = prepared else { Issue.record("wrong target kind"); return }
            let reference = CommitRequestRef(library: fixture.task.library, invocation: .fresh(), request: shared)
            try ocr.submitOutput(job: job.definition.reference, target: .record(.init(reference: reference, mutation: record.mutation)))
            await ocr.work?.value
        }
        let job = try #require(ocr.activeJob)
        #expect(job.bindings.count == 2)
        let labels = job.bindings.map { CoreOCROutputProjection(binding: $0).requestLabel }
        #expect(Set(labels).count == 2)
        let ambiguous = "/ocr output-resolve @current --request " + shared.rawValue.uuidString
        #expect(!fixture.command(ambiguous) && ocr.work == nil && fixture.task.session.commandDraft == ambiguous)
        let chosen = try #require(job.bindings.first)
        #expect(!fixture.command(ambiguous + " --invocation " + chosen.request.reference.invocation.rawValue.uuidString))
        await ocr.work?.value
        #expect(ocr.selected == original.definition.reference && fixture.task.session.commandDraft.isEmpty)
    }

    private func recognize(_ fixture: CoreResourceWorkspaceFixture, text: String, name: String) async throws -> OCRJobSnapshot {
        let source = try await fixture.importFile(try fixture.file(name + ".png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image([text]))), name: name)
        let ocr = try #require(fixture.ocr)
        try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration())
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let job = try #require(ocr.activeJob); #expect(job.isComplete); return job
    }
}

final class CoreOCROutputRecordPort: RecordPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    var expectedJob: OCRJobRef?
    var loseNextReply = false
    private var bound = false
    private var recorded: [LocalRecordRequest] = []
    var bindingWasPresent: Bool { lock.lock(); defer { lock.unlock() }; return bound }
    var requests: [LocalRecordRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot? { try store.readRecord(reference) }
    func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot { try store.readRecordTarget(lookup) }
    func listRecords(limit: Int, after: RecordListCursor?) throws -> RecordPage { try store.listRecords(limit: limit, after: after) }
    func listRecords(on day: CivilDate, limit: Int, after: RecordDayListCursor?) throws -> RecordDayPage {
        try store.listRecords(on: day, limit: limit, after: after)
    }
    func resolveRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? { try store.resolveRecord(reference) }
    func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot> {
        lock.lock(); recorded.append(request); let job = expectedJob, lose = loseNextReply; loseNextReply = false; lock.unlock()
        if let job {
            let value = try store.readOCRJob(job)
            let found = value?.bindings.contains { $0.request == .record(request) } == true
            lock.lock(); bound = found; lock.unlock()
            guard found else { throw CoreOCRSessionError.invalidInput }
        }
        let result = try store.commitRecord(request)
        if lose { throw CoreOCRSessionError.pending }; return result
    }
}

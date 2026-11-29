import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreOCRTaskDescriptionTests {
    @Test func authorizedFirstAppendKeepsTheLaterDirtySharedDraft() async throws {
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, outputTasks: { $0 }); defer { fixture.close() }
        let ocr = try #require(fixture.ocr)
        let job = try await recognizeAndCorrect(in: fixture)
        let create = "/task create Review --body Existing --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(fixture.command(create))
        try #require(fixture.command("/task open Review"))
        let editor = try #require(fixture.workspace.tasks.activeSharedDraft)
        let first = try #require(editor.document.document.blocks.first)
        #expect(!fixture.command("/ocr append-task @current --target Review"))
        try #require(ocr.work != nil)
        editor.title = "Later local title"
        try editor.document.stage(.replaceText(first.id, "Later local text"))
        await ocr.work?.value
        let saved = try fixture.task.store.readTaskDefinitionContent(.name("Review"))
        let bound = try #require(ocr.activeJob?.bindings.first)
        #expect(ocr.outputs?.states[bound.request.reference] == .completed(editor.object))
        #expect(saved.document.blocks.first == first)
        #expect(saved.document.blocks.contains { $0.content == .paragraph("Confirmed correction") })
        #expect(saved.document.relations.map(\.target) == job.pages.map { .fixed($0.input.source) })
        #expect(editor.title == "Later local title" && editor.isDirty)
        #expect(editor.document.document.blocks.first?.content == .paragraph("Later local text"))
        try verifyNoExecution(in: fixture, for: editor.object)
    }

    @Test func originalCommandRecoversTheBoundAndPublishedRepliesWithoutReplacingCurrentDescription() async throws {
        var bindingPort: CoreOCRReplyFaultPort?, publishingPort: DescriptionOutputReplyFaultPort?
        let fixture = try CoreResourceWorkspaceFixture(ocr: true, ocrPort: { store in
            let port = CoreOCRReplyFaultPort(store); bindingPort = port; return port
        }, outputTasks: { store in
            let port = DescriptionOutputReplyFaultPort(store); publishingPort = port; return port
        })
        defer { fixture.close() }
        let ocr = try #require(fixture.ocr), replies = try #require(bindingPort), publisher = try #require(publishingPort)
        let initial = try await recognizeAndCorrect(in: fixture)
        let job = initial.definition.reference, fixed = initial.definition.pages[0].source
        let create = "/task create Review --body Existing --priority p2 --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(fixture.command(create))
        let before = try fixture.task.store.readTaskDefinitionContent(.name("Review"))
        let object = before.definition.reference.object, rule = try fixture.task.store.readRecurringTask(.definition(object))
        let bind = try await loseBindingReply(in: fixture, ocr: ocr, replies: replies, publisher: publisher, job: initial)
        try await publishAfterLaterCorrection(in: fixture, ocr: ocr, job: job, bind: bind, publisher: publisher)
        let saved = try fixture.task.store.readTaskDefinitionContent(.definition(object))
        #expect(saved.definition == before.definition && saved.document.blocks.first == before.document.blocks.first)
        #expect(saved.document.relations.map(\.target) == [.fixed(fixed)])
        #expect(saved.document.blocks.contains { $0.content == .paragraph("Confirmed correction") })
        #expect(!saved.document.blocks.contains { $0.content == .paragraph("Later OCR edit") })
        #expect(try fixture.task.store.readRecurringTask(.definition(object)) == rule)
        try verifyNoExecution(in: fixture, for: object)

        let later = try await retainLaterTargetEdit(in: fixture, ocr: ocr, job: job, bind: bind, publisher: publisher)
        try verifyOneTimeSharedDraftBlocksAppend(in: fixture, ocr: ocr)
        try await verifyReopen(in: fixture, ocr: ocr, job: job, bind: bind, current: later)
    }

    private func recognizeAndCorrect(in fixture: CoreResourceWorkspaceFixture) async throws -> OCRJobSnapshot {
        let source = try await fixture.importFile(try fixture.file("definition-source.png",
            CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["ORANGE SOURCE RECURRENCE"]))), name: "Shared source")
        let ocr = try #require(fixture.ocr)
        try ocr.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration())
        await ocr.work?.value; await fixture.workspace.resourcePreviewWork?.value
        let original = try #require(ocr.activeJob)
        #expect(original.pages.first?.text?.localizedCaseInsensitiveContains("ORANGE") == true)
        let job = original.definition.reference
        try ocr.draft(job: job, ordinal: 0).text = "Confirmed correction"
        try ocr.saveCorrection(job: job, ordinal: 0)
        await ocr.work?.value
        return try #require(ocr.activeJob)
    }

    private func loseBindingReply(in fixture: CoreResourceWorkspaceFixture, ocr: CoreOCRSession, replies: CoreOCRReplyFaultPort,
                                  publisher: DescriptionOutputReplyFaultPort, job: OCRJobSnapshot) async throws -> OCRTargetBinding {
        try #require(fixture.command("/task open Review"))
        let editor = try #require(fixture.workspace.tasks.activeSharedDraft)
        editor.title = "Dirty shared title"
        let source = "/ocr append-task @current --target Review"
        #expect(!fixture.command(source) && fixture.workspace.messageKey == "core.tasks.unsaved")
        #expect(ocr.activeJob?.bindings.isEmpty == true)
        editor.title = "Review"
        replies.loseNextBindingReply = true
        #expect(!fixture.command(source))
        await ocr.work?.value
        #expect(ocr.pending[job.definition.reference] != nil && publisher.commits == 0)
        #expect(try fixture.task.store.readOCRJob(job.definition.reference)?.bindings.count == 1)
        try ocr.recover(job.definition.reference, retry: false)
        await ocr.work?.value
        let binding = try #require(ocr.activeJob?.bindings.first)
        #expect(binding.sourceRevision == job.revision && publisher.commits == 0)
        return binding
    }

    private func publishAfterLaterCorrection(in fixture: CoreResourceWorkspaceFixture, ocr: CoreOCRSession, job: OCRJobRef,
                                             bind: OCRTargetBinding, publisher: DescriptionOutputReplyFaultPort) async throws {
        let reference = bind.request.reference
        try ocr.draft(job: job, ordinal: 0).text = "Later OCR edit"
        try ocr.saveCorrection(job: job, ordinal: 0)
        await ocr.work?.value
        #expect(ocr.activeJob?.bindings.first == bind)
        let draft = try #require(fixture.workspace.tasks.activeSharedDraft)
        draft.title = "Another unsaved title"
        try ocr.recoverOutput(job: job, request: reference, retry: true)
        await ocr.work?.value
        #expect(ocr.outputs?.states[reference] == .dirtyDraft && publisher.commits == 0)
        draft.title = "Review"
        try ocr.recoverOutput(job: job, request: reference, retry: true)
        await ocr.work?.value
        #expect(ocr.outputs?.states[reference] == .uncertain && publisher.commits == 1)
    }

    private func verifyNoExecution(in fixture: CoreResourceWorkspaceFixture, for object: ObjectRef) throws {
        let scope = try OccurrencePlanRange(dates: .singleDay(.init(year: 2026, month: 3, day: 2)), zone: .init("UTC"))
        let items = try fixture.task.store.listTaskPlans(in: scope, limit: 20).items
        let row = try #require(items.first { $0.reference.task == object })
        #expect(try fixture.task.store.readTask(row.reference) == nil)
    }

    private func retainLaterTargetEdit(in fixture: CoreResourceWorkspaceFixture, ocr: CoreOCRSession, job: OCRJobRef, bind: OCRTargetBinding,
                                       publisher: DescriptionOutputReplyFaultPort) async throws -> TaskDefinitionContent {
        try #require(fixture.command("/task open Review"))
        let editor = try #require(fixture.workspace.tasks.activeSharedDraft)
        let block = try ContentBlock(id: .fresh(), content: .paragraph("Later target edit"))
        try editor.document.stage(.insert(block, before: nil))
        try #require(fixture.command("/task draft-save @current"))
        let latest = try fixture.task.store.readTaskDefinitionContent(.name("Review"))
        fixture.workspace.tasks.commandDraft = "Later command input"
        try ocr.recoverOutput(job: job, request: bind.request.reference, retry: true)
        await ocr.work?.value
        #expect(editor.baseline == latest && latest.document.blocks.last == block && publisher.commits == 1)
        #expect(fixture.workspace.tasks.commandDraft == "Later command input")
        return latest
    }

    private func verifyReopen(in fixture: CoreResourceWorkspaceFixture, ocr: CoreOCRSession, job: OCRJobRef, bind: OCRTargetBinding,
                              current: TaskDefinitionContent) async throws {
        #expect(fixture.workspace.checkCanClose())
        try fixture.task.store.close()
        ocr.retire()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let restored = CoreOCRSession(port: reopened, resources: reopened, library: fixture.task.library, commandBuffer: .init(),
            outputs: CoreOCROutputs(tasks: reopened, records: reopened))
        try restored.open(job); await restored.work?.value
        #expect(restored.activeJob?.bindings.first == bind)
        try restored.recoverOutput(job: job, request: bind.request.reference, retry: true)
        await restored.work?.value
        let object = current.definition.reference.object
        #expect(restored.outputs?.states[bind.request.reference] == .completed(object))
        #expect(try reopened.readTaskDefinitionContent(.definition(object)) == current)
    }

    private func verifyOneTimeSharedDraftBlocksAppend(in fixture: CoreResourceWorkspaceFixture, ocr: CoreOCRSession) throws {
        try #require(fixture.command("/task create Single"))
        let observed = try fixture.task.store.readTaskDefinitionContent(.name("Single"))
        let tasks = fixture.workspace.tasks
        try #require(tasks.invoke(.open, input: .init(definitionContent: observed)))
        let draft = try #require(tasks.activeSharedDraft)
        #expect(tasks.activeEditDraft == nil)
        draft.title = "Local unsaved title"
        let bindings = ocr.activeJob?.bindings
        #expect(!fixture.command("/ocr append-task @current --target Single"))
        #expect(fixture.workspace.messageKey == "core.tasks.unsaved" && ocr.activeJob?.bindings == bindings)
        draft.title = "Single"
        tasks.commandDraft = "Later command input"
    }
}

private final class DescriptionOutputReplyFaultPort: TaskAggregatePersistencePort, TaskDefinitionContentPort,
    OCRTaskDescriptionOutputPort, @unchecked Sendable {
    let store: TemporaryTaskStore
    private let lock = NSLock()
    private var recorded = 0
    var commits: Int { lock.withLock { recorded } }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(reference) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot { try store.readTarget(lookup) }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> { try store.commit(request) }
    func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(request) }
    func readTaskDefinitionContent(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent { try store.readTaskDefinitionContent(lookup) }
    func listTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        try store.listTaskDefinitions(limit: limit, after: after)
    }
    func commitTaskDefinition(_ request: TaskDefinitionRequest) throws -> CommitOutcome<TaskDefinitionContent> {
        try store.commitTaskDefinition(request)
    }
    func resolveTaskDefinition(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try store.resolveTaskDefinition(reference)
    }
    func commitOCRTaskDescription(job: OCRJobRef, request: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent> {
        lock.withLock { recorded += 1 }
        guard case .committed = try store.commitOCRTaskDescription(job: job, request: request) else { throw CoreOCRSessionError.invalidInput }
        return .indeterminate(request)
    }
    func resolveOCRTaskDescription(job: OCRJobRef, request: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try store.resolveOCRTaskDescription(job: job, request: request)
    }
}

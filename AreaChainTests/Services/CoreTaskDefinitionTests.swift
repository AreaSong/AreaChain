import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskDefinitionTests {
    @Test func currentSourcesOpenTheSameSharedDraftBeforeAnyOccurrenceExists() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: host))
        await host.work?.value
        let workspace = try #require(host.workspace)
        let tasks = workspace.tasks
        try #require(submit(create, workspace))
        let original = try tasks.definitions.read(.name("Review"), library: tasks.library)
        let object = original.definition.reference.object
        let search = try #require(workspace.search)
        try #require(submit("/search query Needle", workspace))
        await search.pendingOperation?.value
        try #require(submit("/search open " + selector(object), workspace))
        await search.pendingOperation?.value
        let preview = try #require(workspace.preview)
        #expect(preview.object.owner.object == object && preview.definition == original.definition.reference)
        guard case .block = preview.document.location else { Issue.record("Expected the matching body block"); return }
        workspace.editPreviewedTask(preview, tab: workspace.navigation.tabGeneration, port: tasks.documentPortGeneration)
        let draft = try #require(tasks.activeSharedDraft)
        #expect(tasks.activeEditDraft == nil && draft.object == object && !workspace.hasPreview)
        #expect(draft.document.location == preview.document.location)
        #expect(!search.isPresented && workspace.definitionSearchReturn != nil)
        draft.title = "Revised review"
        #expect(workspace.hasWindowCloseProtection(excluding: nil))
        #expect(!submit("/task edit Review --title Ignored", workspace))
        #expect(draft.title == "Revised review")
        try #require(submit("/content table-add @current --owner task --draft", workspace))
        try #require(submit("/task draft-save @current", workspace))
        try #require(submit("/task priority \"Revised review\" --priority p3", workspace))
        try await verifyHistory(workspace, object: object)
        try #require(workspace.open(.fixed(draft.baseline.document.version), position: .object))
        #expect(workspace.hasPreview && workspace.definitionSearchReturn == nil)
        try #require(submit("/content close", workspace))
        #expect(!workspace.hasPreview && workspace.definitionSearchReturn != nil && tasks.activeSharedDraft === draft)
        #expect(!search.isPresented)
        let searchSource = search.source
        try #require(submit("/content close", workspace))
        await search.pendingOperation?.value
        #expect(search.isPresented && search.source != searchSource && search.query?.text == "Needle")
        #expect(search.items.first?.title == "Revised review")
        try #require(submit("/tag create Shared", workspace))
        try #require(submit("/tag assign Shared --kind task --target \"Revised review\"", workspace))
        try #require(submit("/tag find Shared", workspace))
        try #require(submit("/tag open-member Shared --kind task --target \"Revised review\"", workspace))
        #expect(tasks.activeSharedDraft === draft && tasks.activeEditDraft == nil)
        try #require(submit("/tag back", workspace))
        #expect(workspace.navigation.selectedTab == .tags)
        try verifyCurrentAndFixedReferences(in: workspace, object: object)
        try #require(submit("/task refresh --scope references", workspace))
        #expect(tasks.definitions.candidates.map { $0.definition.reference.object } == [object])
        try #require(submit("/task list --plan-from 2026-03-02 --plan-through 2026-03-06 --zone UTC", workspace))
        let plans = try #require(tasks.recurrence.range)
        for row in plans.items { #expect(try tasks.port.readTask(row.reference) == nil) }
        let selected = try #require(plans.items.first?.reference)
        #expect(!submit("/task complete \"Revised review\"", workspace))
        try #require(submit("/task complete " + occurrence(selected), workspace))
        #expect(!submit("/task complete " + selector(object), workspace))
        #expect(try tasks.readTarget(.occurrence(selected)).occurrence.state == .completed)
        let second = try #require(plans.items.dropFirst().first?.reference)
        try #require(submit("/task complete " + occurrence(second), workspace))
        #expect(!submit("/task complete \"Revised review\"", workspace))
        for execution in [selected, second] {
            try #require(submit("/task open " + occurrence(execution), workspace))
            #expect(tasks.activeEditDraft?.shared === draft)
        }
        let toolbar = workspace.documentActions(draft.document, save: {}, discard: {})
        let oldMount = CoreTaskSharedTicket(draft, in: tasks, navigation: workspace.navigation)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))
        toolbar.insertReference()
        #expect(workspace.referencePicker == nil && !workspace.owns(draft.document) && !oldMount.matches(in: tasks))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: host))
        await host.work?.value
        let reopened = try #require(host.workspace)
        let saved = try reopened.tasks.definitions.read(.definition(object), library: reopened.library)
        #expect(saved.definition.title == "Revised review" && saved.document.blocks.count == 2)
        #expect(try reopened.tasks.readTarget(.occurrence(selected)).occurrence.state == .completed)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))
    }

    @Test func anOldPickerCannotApplyToALaterDraft() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: host))
        await host.work?.value
        let workspace = try #require(host.workspace)
        try #require(submit(create, workspace))
        try #require(submit("/task open Review", workspace))
        let task = try #require(workspace.tasks.activeSharedDraft)
        workspace.referencePicker = .init(editorID: task.document.id, replacing: nil)
        let old = try #require(CoreReferencePickerTicket(workspace))
        try #require(submit("/record create --title Later", workspace))
        let record = try workspace.records.readTarget(.name("Later"))
        try #require(workspace.records.open(record.metadata.reference.object))
        let destination = try #require(workspace.records.drafts[record.metadata.reference.object]?.document)
        workspace.referencePicker = .init(editorID: destination.id, replacing: nil)
        workspace.chooseReference(task.object, fixed: false, ticket: old)
        #expect(workspace.referencePicker?.editorID == destination.id && !destination.isDirty)
        let live = try #require(CoreReferencePickerTicket(workspace))
        let staleTaskToolbar = workspace.documentActions(task.document, save: {}, discard: {})
        workspace.tasks.cancelEditing()
        staleTaskToolbar.insertReference()
        #expect(workspace.referencePicker?.editorID == destination.id && !workspace.owns(task.document))
        workspace.chooseReference(task.object, fixed: true, expected: task.document.baseline.version, ticket: live)
        #expect(workspace.referencePicker == nil && destination.document.relations.count == 1)
    }

    @Test func fixedPickerSelectionRetainsTheRenderedVersionAcrossAnUpdate() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession(withSource: false)
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library create", in: host)
        await host.work?.value
        let workspace = try #require(host.workspace)
        try #require(submit("/record create Before --title Target", workspace))
        try #require(submit("/record create Source --title Source", workspace))
        let initial = try workspace.records.readTarget(.name("Target"))
        try #require(submit("/record open Source", workspace))
        let source = try #require(workspace.records.activeDraft)
        let toolbar = workspace.documentActions(source.document, save: {}, discard: {})
        toolbar.insertReference()
        let ticket = try #require(CoreReferencePickerTicket(workspace))
        try #require(submit("/record edit Target --body After", workspace))
        let object = initial.metadata.reference.object
        let updated = try workspace.records.readTarget(.reference(object))
        #expect(updated.document.version != initial.document.version)
        workspace.chooseReference(object, fixed: true, expected: initial.document.version, ticket: ticket)
        #expect(workspace.referencePicker == nil)
        #expect(source.document.document.relations.map(\.target) == [.fixed(initial.document.version)])
        try #require(submit("/record draft-save Source", workspace))
        let saved = try workspace.records.readTarget(.name("Source"))
        #expect(saved.document.relations.map(\.target) == [.fixed(initial.document.version)])
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))
    }

    @Test func recoveryKeepsLaterInputAndDoesNotDisplayTheEarlierStoredReceiptAsCurrent() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let fields = ["title": "Recover", "repeat": "daily", "repeat-from": "2026-03-02", "repeat-zone": "UTC", "repeat-plan": "all-day"]
        let creation = try CoreTaskRecurrenceInput.creation(fields, library: fixture.library)
        guard case .committed = try fixture.store.createRecurringTask(creation) else { throw CoreTaskFailure.reportedFailure }
        let port = DefinitionReplyLossPort(fixture.store)
        let session = CoreTaskSession(port: port, library: fixture.library)
        session.beginDefinitionEditing(try port.readTaskDefinitionContent(.name("Recover")))
        let draft = try #require(session.activeSharedDraft)
        draft.title = "First saved title"
        session.commandDraft = "/task draft-save @current"
        #expect(!session.submitCommand() && session.hasPendingWrite && !session.prepareToClose())
        let saved = try port.readTaskDefinitionContent(.definition(draft.object))
        #expect(saved.definition.title == "First saved title")
        let newer = TaskDefinitionRequest(reference: fixture.request(), edit: .init(expected: saved.definition.reference,
            newRevision: .fresh(), title: "Current elsewhere",
            documentContext: .init(owner: saved.document.owner, expectedRevision: saved.document.revision, newRevision: .fresh())))
        guard case .committed = try fixture.store.commitTaskDefinition(newer) else { throw CoreTaskFailure.reportedFailure }
        session.commandDraft = "Later search"
        #expect(session.invoke(.resolve) && !session.hasPendingWrite)
        #expect(draft.title == "Current elsewhere" && !draft.isDirty && session.commandDraft == "Later search")
    }

    private let create = "/task create Review --body Needle --repeat weekly --repeat-weekdays mon,wed,fri"
        + " --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"

    private func verifyHistory(_ workspace: CoreWorkspaceSession, object: ObjectRef) async throws {
        let draft = try #require(workspace.tasks.activeSharedDraft)
        let current = draft.baseline, history = try #require(workspace.businessHistory)
        try #require(submit("/undo", workspace))
        await history.work?.value
        #expect(draft.baseline.definition.priority != current.definition.priority && draft.baseline.document == current.document)
        try #require(submit("/undo", workspace))
        await history.work?.value
        #expect(draft.baseline.definition.title == "Review" && draft.baseline.document.blocks.count == 1)
        for _ in 0..<2 {
            try #require(submit("/redo", workspace))
            await history.work?.value
        }
        #expect(draft.object == object && draft.baseline.definition.title == current.definition.title)
        #expect(draft.baseline.document.blocks == current.document.blocks && draft.baseline.definition.priority == current.definition.priority)
    }

    private func verifyCurrentAndFixedReferences(in workspace: CoreWorkspaceSession, object: ObjectRef) throws {
        try #require(submit("/record create --title Link", workspace))
        try #require(submit("/content reference-add Link --owner record --to \"Revised review\" --to-owner task", workspace))
        let record = try workspace.records.readTarget(.name("Link"))
        #expect(record.document.relations.first?.target == .current(object))
        try #require(workspace.open(.current(object), position: .object))
        let reference = try #require(workspace.preview)
        #expect(reference.definition != nil)
        try #require(workspace.open(.fixed(reference.object.document.version), position: .object))
        #expect(workspace.preview?.definition == nil && workspace.preview?.object.owner.object == object)
        workspace.dismissPreview()
    }

    private func submit(_ value: String, _ workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = value
        return workspace.submit(value)
    }

    private func selector(_ object: ObjectRef) -> String { "id:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString)" }

    private func occurrence(_ ref: OccurrenceRef) -> String {
        "occ:\(ref.task.library.rawValue.uuidString)/\(ref.task.object.rawValue.uuidString)/\(ref.occurrence.rawValue.uuidString)"
    }
}

private final class DefinitionReplyLossPort: TaskAggregatePersistencePort, TaskDefinitionContentPort, Sendable {
    let store: TemporaryTaskStore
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
        guard case .committed = try store.commitTaskDefinition(request) else { throw CoreTaskFailure.reportedFailure }
        return .indeterminate(request.reference)
    }
    func resolveTaskDefinition(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try store.resolveTaskDefinition(reference)
    }
}

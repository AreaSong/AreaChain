import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreRecordWorkspaceTests {
    @Test func bothConsumersSaveTheSameStructuredEditorWithoutReplacingStableIDs() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        let task = try fixture.seed("Task")
        fixture.session.beginEditing(task)
        let taskDraft = try #require(fixture.session.activeEditDraft)
        let recordEditor = records.creator.document
        for editor in [taskDraft.document, recordEditor] {
            try CoreDocumentOperations.apply(.insertText(.heading, text: "Heading", before: nil), to: editor)
            try CoreDocumentOperations.apply(.insertTable(before: nil), to: editor)
            let block = try #require(editor.document.blocks.last)
            guard case .table(let table) = block.content else { Issue.record("missing table"); return }
            try CoreDocumentOperations.apply(.setCell(block.id, row: table.rows[0].id, column: table.columns[0], text: "cell"), to: editor)
            try CoreDocumentOperations.apply(.insertRow(block.id, before: table.rows[0].id), to: editor)
            try CoreDocumentOperations.apply(.moveColumn(block.id, table.columns[0], before: nil), to: editor)
        }
        let taskBlocks = taskDraft.document.document.blocks, recordBlocks = recordEditor.document.blocks
        #expect(fixture.session.save(taskDraft))
        #expect(records.saveCreator())
        #expect(try fixture.store.readTask(task.occurrence.reference)?.document.blocks == taskBlocks)
        let saved = try #require(records.items.first)
        #expect(saved.document.blocks == recordBlocks)
        #expect(records.activeDraft?.document === recordEditor)
        let object = saved.metadata.reference.object
        let reopened = try CoreRecordSession(port: fixture.store, library: fixture.library, commandBuffer: .init())
        #expect(reopened.refresh() && reopened.open(object))
        #expect(reopened.activeDraft?.document.document.blocks == recordBlocks)
    }

    @Test func completeCommandsUseSharedOperationsAndRespectOnlyTheConflictingDraft() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        #expect(command("/record create \"first\" --title \"A\"", workspace))
        #expect(command("/record create \"second\" --title \"B\"", workspace))
        let a = try records.readTarget(.name("A")), b = try records.readTarget(.name("B"))
        #expect(records.open(a.metadata.reference.object))
        let draft = try #require(records.activeDraft)
        try CoreDocumentOperations.apply(.insertText(.quote, text: "unique draft", before: nil), to: draft.document)
        let before = try fixture.store.readRecord(a.metadata.reference.object)
        let blocked = "/content table-add \"A\" --owner record"
        #expect(!command(blocked, workspace))
        #expect(fixture.session.commandDraft == blocked)
        #expect(try fixture.store.readRecord(a.metadata.reference.object) == before)
        #expect(draft.document.isDirty)
        #expect(command("/content table-add \"B\" --owner record", workspace))
        #expect(try fixture.store.readRecord(b.metadata.reference.object)?.document.blocks.count == 2)
        #expect(command("/record draft-save @current", workspace))
        #expect(!draft.isDirty)
        #expect(command("/content block-add @current --owner record --draft --kind quote --text \"later\"", workspace))
        #expect(draft.isDirty)
        #expect(command("/record draft-discard @current", workspace))
        #expect(records.drafts[a.metadata.reference.object] == nil)
    }

    @Test func richPlainTextEditRejectsInsteadOfFlatteningAndPrivateNeverWrites() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        #expect(command("/record create --title \"Rich\"", workspace))
        #expect(command("/content table-add \"Rich\" --owner record", workspace))
        let old = try records.readTarget(.name("Rich"))
        #expect(!command("/record edit \"Rich\" --body \"flatten\"", workspace))
        #expect(try records.readTarget(.name("Rich")) == old)
        #expect(!command("/record create \"private\" --private", workspace))
        #expect(try fixture.store.listRecords(limit: 100, after: nil).items.count == 1)
    }

    @Test func referencesKeepRelationAndBlockIdentityAndUseRealBacklinksAndExactLocation() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        let task = try fixture.seed("Target task")
        #expect(records.createCommand(fields: ["title": "Record", "body": "text"], protection: .ordinary, source: ""))
        let value = try records.readTarget(.name("Record"))
        let editor = CoreDocumentEditorSession(value.document)
        try CoreDocumentOperations.apply(.insertReference(.current(task.definition.reference.object), before: nil), to: editor)
        let referenceBlock = try #require(editor.document.blocks.last)
        guard case .reference(_, let relation) = referenceBlock.content else { Issue.record("missing ref"); return }
        #expect(records.documentCommand(value, operation: .insertReference(.current(task.definition.reference.object), before: nil),
            command: records.commandBuffer.capture("")))
        let stored = try records.readTarget(.name("Record"))
        let storedBlock = try #require(stored.document.blocks.last)
        guard case .reference(_, let storedRelation) = storedBlock.content else { Issue.record("missing stored ref"); return }
        let backlinks = try fixture.store.readBacklinks(to: task.definition.reference.object)
        #expect(backlinks == [storedRelation])
        let exact = try fixture.store.readLocation(.current(stored.metadata.reference.object), position: .block(storedBlock.id))
        #expect(exact.location.position == .block(storedBlock.id))
        #expect(records.documentCommand(stored, operation: .replaceReference(storedBlock.id, .fixed(task.document.version)),
            command: records.commandBuffer.capture("")))
        let changed = try records.readTarget(.name("Record"))
        guard case .reference(_, let replaced) = changed.document.blocks.last?.content else { Issue.record("missing replaced ref"); return }
        #expect(replaced.id == storedRelation.id && replaced.source == storedRelation.source)
        #expect(changed.document.blocks.last?.id == storedBlock.id)
        #expect(relation.id != storedRelation.id)
        #expect(throws: (any Error).self) { try fixture.store.readLocation(.current(stored.metadata.reference.object), position: .block(.fresh())) }
        let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": task.definition.title, "body": "new"], item: task, library: fixture.library)
        let result = try fixture.store.commit(.init(reference: fixture.request(), mutation: mutation))
        guard case .committed(let receipt) = result else { Issue.record("应提交较新的正文"); return }
        #expect(try fixture.store.readLocation(replaced.target, position: .object).object.document == task.document)
        let current = try fixture.store.readLocation(.current(task.definition.reference.object), position: .object)
        #expect(current.object.document == receipt.output.document && current.object.document != task.document)
        #expect(try fixture.store.readBacklinks(to: task.definition.reference.object) == [replaced])
    }

    @Test func recordMetadataUsesPreparedDayAndCreationTimeAndNoChangeKeepsModificationTime() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let records = try CoreRecordSession(port: fixture.store, library: fixture.library, commandBuffer: .init(),
            clock: { date }, calendar: { calendar })
        records.creator.title = "title only"
        #expect(records.saveCreator())
        let draft = try #require(records.activeDraft)
        let original = draft.baseline
        #expect(original.metadata.title == "title only")
        #expect(CoreRecordDates.key(original.metadata.day) == "2023-11-14")
        #expect(original.metadata.createdAt == original.metadata.modifiedAt)
        #expect(records.save(draft))
        #expect(draft.baseline == original)
    }

    @Test func taskDraftSaveCommandsPreserveConflictAndUncertainFeedbackAndAcknowledgeTheirInput() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let task = try fixture.seed("Draft task")
        fixture.session.beginEditing(task)
        let draft = try #require(fixture.session.activeEditDraft)
        draft.title = "Submitted"; draft.body = "submitted body"
        fixture.port.behavior = .loseReply
        let source = "/task draft-save @current"
        fixture.session.commandDraft = source
        #expect(!fixture.session.submitCommand())
        #expect(fixture.session.messageKey == "core.tasks.uncertain")
        #expect(fixture.session.pendingRequest != nil && fixture.session.commandDraft == source)
        #expect(fixture.session.invoke(.resolve))
        #expect(fixture.session.commandDraft.isEmpty)
        let other = try fixture.seed("Conflict task")
        fixture.session.beginEditing(other)
        let conflict = try #require(fixture.session.activeEditDraft)
        conflict.body = "unique input"
        let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": "remote", "body": "remote"],
            item: other, library: fixture.library)
        _ = try fixture.store.commit(.init(reference: fixture.request(), mutation: mutation))
        fixture.session.commandDraft = source
        #expect(!fixture.session.submitCommand())
        #expect(fixture.session.messageKey == "core.tasks.conflict")
        #expect(fixture.session.commandDraft == source && conflict.body == "unique input")
        #expect(fixture.session.pendingRequest == nil)
    }

    @Test func referenceCommandsNavigateExactObjectsAndLocationsThenReturnToTheSourceEditor() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        let task = try fixture.seed("Navigation task")
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        navigation.selectedTab = .diary
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store, navigation: navigation)
        let object = task.definition.reference.object
        let reference = "id:" + object.library.rawValue.uuidString + "/" + object.object.rawValue.uuidString
        #expect(command("/content open " + reference + " --owner task", workspace))
        #expect(workspace.preview?.object.document == task.document)
        #expect(navigation.selectedTab == .allItems)
        let originalPreview = workspace.preview
        let bad = "/content open " + reference + " --owner task --block " + UUID().uuidString
        #expect(!command(bad, workspace))
        #expect(workspace.preview === originalPreview)
        #expect(fixture.session.commandDraft == bad)
        #expect(command("/content close", workspace))
        #expect(workspace.preview == nil && navigation.selectedTab == .diary)
        #expect(command("/content backlinks " + reference + " --owner task", workspace))
        #expect(workspace.backlinks.isEmpty)
        #expect(command("/task open \"Navigation task\"", workspace))
        #expect(workspace.preview == nil && navigation.selectedTab == .allItems)
        #expect(fixture.session.activeEditDraft?.baseline.occurrence.reference == task.occurrence.reference)
    }

    @Test func helpAndPreparationCompletionComeFromTheRegisteredCommandMetadata() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        let entries = CoreCommandCatalog.entries(registry: workspace.registry, locale: Locale(identifier: "en"), input: "/content row")
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.synopsis.contains("--owner <task|record>") })
        let recordEntries = CoreCommandCatalog.entries(registry: workspace.registry, locale: Locale(identifier: "zh-Hans"), input: "/记录")
        #expect(Set(recordEntries.map(\.id)) == Set(CoreRecordOperation.allCases.map(\.rawValue)))
        #expect(recordEntries.first { $0.id == "record.recycle" }?.synopsis == "/记录 回收 <target>")
        #expect(recordEntries.first { $0.id == "record.restore" }?.synopsis == "/记录 恢复 <target>")
        #expect(recordEntries.first { $0.id == "record.inspect-recycled" }?.synopsis == "/记录 检查回收记录 <target>")
        #expect(recordEntries.first { $0.id == "record.list" }?.synopsis == "/记录 列表 [--day <text>] [--recycled <true|false>]")
        let englishList = CoreCommandCatalog.entries(registry: workspace.registry, locale: Locale(identifier: "en"), input: "/record list")
        #expect(englishList.map(\.synopsis) == ["/record list [--day <text>] [--recycled <true|false>]"])
        #expect(recordEntries.first { $0.id == "record.refresh" }?.synopsis == "/记录 刷新 [--scope <records|references>]")
        #expect(recordEntries.first { $0.id == "record.more" }?.synopsis == "/记录 更多 [--scope <records|references>]")
        #expect(command("/", workspace))
        #expect(workspace.tasks.commandBuffer.commandHelp != nil)
        #expect(records.items.isEmpty && fixture.session.items.isEmpty)
    }

    @Test func completeStructuredCommandsReachBlockTableAndReferenceOperationsThroughOneRegistry() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let records = try records(fixture)
        _ = try fixture.seed("Target")
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        #expect(command("/record create body --title Matrix", workspace))
        func apply(_ operation: String, _ options: String = "") -> Bool {
            command("/content " + operation + " Matrix --owner record " + options, workspace)
        }
        #expect(apply("table-add"))
        let initial = try records.readTarget(.name("Matrix"))
        let tableBlock = try #require(initial.document.blocks.last)
        guard case .table(let table) = tableBlock.content else { Issue.record("missing table"); return }
        let block = " --block " + tableBlock.id.rawValue.uuidString
        let row = table.rows[0].id.rawValue.uuidString, column = table.columns[0].rawValue.uuidString
        #expect(apply("cell-set", block + " --row " + row + " --column " + column + " --text changed"))
        #expect(apply("row-add", block))
        #expect(apply("row-move", block + " --row " + row))
        #expect(apply("row-remove", block + " --row " + row))
        #expect(apply("column-add", block))
        #expect(apply("column-move", block + " --column " + column))
        #expect(apply("column-remove", block + " --column " + column))
        #expect(apply("block-add", "--kind checklist --text check"))
        let list = try #require(try records.readTarget(.name("Matrix")).document.blocks.last)
        let listID = list.id.rawValue.uuidString
        #expect(apply("checklist", "--block " + listID + " --checked"))
        #expect(apply("text-set", "--block " + listID + " --text renamed"))
        #expect(apply("block-move", "--block " + listID + " --before " + tableBlock.id.rawValue.uuidString))
        #expect(apply("block-remove", "--block " + listID))
        #expect(apply("reference-add", "--to Target --to-owner task"))
        let ref = try #require(try records.readTarget(.name("Matrix")).document.blocks.last)
        #expect(apply("reference-change", "--block " + ref.id.rawValue.uuidString + " --to Matrix --to-owner record"))
        let saved = try records.readTarget(.name("Matrix"))
        #expect(saved.document.blocks.contains { $0.id == tableBlock.id })
        #expect(saved.document.blocks.last?.id == ref.id)
        #expect(records.open(saved.metadata.reference.object))
        #expect(apply("block-add", "--draft --text local"))
        #expect(apply("draft-undo", "--draft"))
        #expect(apply("draft-redo", "--draft"))
        #expect(try records.readTarget(.name("Matrix")) == saved)
    }

    @Test(arguments: ["task", "record"])
    func commandReceiptsRefreshOnlyCleanEditorsIncludingNoChangeAndPreviewReturn(owner: String) throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let reply = CoreRecordAcknowledgementPort(fixture.store)
        let records = try CoreRecordSession(port: reply, library: fixture.library, commandBuffer: fixture.session.commandBuffer)
        _ = try fixture.seed("T")
        #expect(records.createCommand(fields: ["title": "R", "body": "body"], protection: .ordinary, source: ""))
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        let name = owner == "task" ? "T" : "R"
        #expect(command("/" + owner + " open " + name, workspace))
        let original = try editor(owner, workspace: workspace)
        let object = original.document.owner.object
        #expect(command("/content table-add " + name + " --owner " + owner, workspace))
        let saved = try #require(try fixture.store.readObjectDocument(object))
        #expect(try editor(owner, workspace: workspace).document == saved.document)
        #expect(saved.document.blocks.count == original.document.blocks.count + 1)
        #expect(command("/content open " + name + " --owner " + owner, workspace))
        #expect(workspace.preview?.document.document == saved.document)
        #expect(command("/content close", workspace))
        #expect(try editor(owner, workspace: workspace).document == saved.document)
        try externalRichEdit(owner, object: object, fixture: fixture)
        #expect(command("/" + owner + " edit " + name + " --title " + name, workspace))
        let latest = try #require(try fixture.store.readObjectDocument(object))
        #expect(try editor(owner, workspace: workspace).document == latest.document)
        #expect(latest.document.blocks.count == saved.document.blocks.count + 1)
        if owner == "task" {
            let request = try #require(fixture.port.requests.last)
            guard case .some(.noChange) = try fixture.store.resolve(request.reference) else { Issue.record("expected noChange"); return }
        } else {
            let request = try #require(reply.requests.last)
            guard case .some(.noChange) = try fixture.store.resolveRecord(request.reference) else { Issue.record("expected noChange"); return }
        }
    }

    @Test(arguments: ["task", "record"])
    func commandAcknowledgementRetainsLaterDirtyInputAndItsOriginalCAS(owner: String) throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let reply = CoreRecordAcknowledgementPort(fixture.store)
        let records = try CoreRecordSession(port: reply, library: fixture.library, commandBuffer: fixture.session.commandBuffer)
        _ = try fixture.seed("T")
        #expect(records.createCommand(fields: ["title": "R", "body": "body"], protection: .ordinary, source: ""))
        let workspace = CoreWorkspaceSession(tasks: fixture.session, records: records, objects: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        let name = owner == "task" ? "T" : "R"
        #expect(command("/" + owner + " open " + name, workspace))
        let original = try editor(owner, workspace: workspace), baseline = original.baseline
        let object = baseline.owner.object, block = try #require(baseline.blocks.first)
        if owner == "task" { fixture.port.behavior = .loseReply } else { reply.loseNextReply() }
        #expect(!command("/content table-add " + name + " --owner " + owner, workspace))
        try original.stage(.replaceText(block.id, "later unique input"))
        if owner == "task" { #expect(fixture.session.invoke(.resolve)) }
        else { #expect(workspace.invokeRecord(.resolve, input: .init(target: object))) }
        #expect(try editor(owner, workspace: workspace) === original)
        #expect(original.baseline == baseline)
        #expect(try original.text(at: .block(block.id)) == "later unique input")
        #expect(try fixture.store.readObjectDocument(object)?.document.blocks.count == baseline.blocks.count + 1)
        if owner == "task" { #expect(!fixture.session.save(try #require(fixture.session.activeEditDraft))) }
        else { #expect(!records.save(try #require(records.activeDraft))) }
        #expect(try original.text(at: .block(block.id)) == "later unique input")
    }

    @Test func anotherTaskPendingNeverLeavesAnUnsubmittedEditorPermanentlyPending() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("Pending A"), b = try fixture.seed("Draft B")
        fixture.session.beginEditing(a)
        let first = try #require(fixture.session.activeEditDraft)
        first.body = "submitted A"
        fixture.port.behavior = .loseReply
        #expect(!fixture.session.save(first))
        let request = try #require(fixture.session.pendingRequest)
        fixture.session.beginEditing(b)
        let second = try #require(fixture.session.activeEditDraft)
        second.body = "unique B"
        #expect(!fixture.session.save(second))
        #expect(second.document.pending == nil)
        #expect(fixture.session.pendingRequest == request)
        #expect(second.body == "unique B")
        #expect(fixture.session.invoke(.resolve))
        #expect(fixture.session.save(second))
        #expect(try fixture.store.readTask(b.occurrence.reference).map(CoreTaskEditDraft.text) == "unique B")
    }

    private func editor(_ owner: String, workspace: CoreWorkspaceSession) throws -> CoreDocumentEditorSession {
        if owner == "task" { return try #require(workspace.tasks.activeEditDraft?.document) }
        return try #require(workspace.records.activeDraft?.document)
    }

    private func externalRichEdit(_ owner: String, object: ObjectRef, fixture: CoreTaskSessionFixture) throws {
        if owner == "task" {
            let value = try fixture.store.readTarget(.definition(object))
            let editor = CoreDocumentEditorSession(value.document)
            try CoreDocumentOperations.apply(.insertText(.quote, text: "external", before: nil), to: editor)
            let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": value.definition.title], item: value,
                library: fixture.library, document: editor.prepareSubmission())
            _ = try fixture.store.commit(.init(reference: fixture.request(), mutation: mutation))
        } else {
            let value = try fixture.store.readRecordTarget(.reference(object))
            let draft = try CoreRecordEditDraft(value)
            try CoreDocumentOperations.apply(.insertText(.quote, text: "external", before: nil), to: draft.document)
            let mutation = try CoreRecordRequests.edit(draft, submission: draft.document.prepareSubmission(), at: .now, calendar: .current)
            _ = try fixture.store.commitRecord(.init(reference: fixture.request(), mutation: mutation))
        }
    }

    private func records(_ fixture: CoreTaskSessionFixture) throws -> CoreRecordSession {
        try .init(port: fixture.store, library: fixture.library, commandBuffer: fixture.session.commandBuffer)
    }
    private func command(_ source: String, _ workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = source
        return workspace.tasks.submitCommand()
    }
}

final class CoreRecordAcknowledgementPort: RecordPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var losesReply = false
    private var recorded: [LocalRecordRequest] = []
    private var nextTargetRead: (() throws -> Void)?
    private var nextCurrentRead: (() throws -> Void)?
    private var dayListFails = false
    var requests: [LocalRecordRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func loseNextReply() { lock.lock(); losesReply = true; lock.unlock() }
    func failNextDayList() { lock.lock(); dayListFails = true; lock.unlock() }
    func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot? {
        lock.lock(); let action = nextCurrentRead; nextCurrentRead = nil; lock.unlock()
        try action?()
        return try store.readRecord(reference)
    }
    func afterNextCurrentRead(_ action: @escaping () throws -> Void) {
        lock.lock(); defer { lock.unlock() }; nextCurrentRead = action
    }
    func afterNextTargetRead(_ action: @escaping () throws -> Void) {
        lock.lock(); defer { lock.unlock() }; nextTargetRead = action
    }
    func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        let snapshot = try store.readRecordTarget(lookup)
        lock.lock(); let action = nextTargetRead; nextTargetRead = nil; lock.unlock()
        try action?()
        return snapshot
    }
    func listRecords(limit: Int, after: RecordListCursor?) throws -> RecordPage { try store.listRecords(limit: limit, after: after) }
    func listRecords(on day: CivilDate, limit: Int, after: RecordDayListCursor?) throws -> RecordDayPage {
        lock.lock(); let fails = dayListFails; dayListFails = false; lock.unlock()
        if fails { throw TaskPersistenceError.unavailable }
        return try store.listRecords(on: day, limit: limit, after: after)
    }
    func resolveRecord(_ request: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? { try store.resolveRecord(request) }
    func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot> {
        lock.lock(); let losesReply = self.losesReply; self.losesReply = false; recorded.append(request); lock.unlock()
        let result = try store.commitRecord(request)
        return losesReply ? .indeterminate(request.reference) : result
    }
}

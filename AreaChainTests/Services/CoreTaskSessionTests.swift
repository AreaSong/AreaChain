import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskSessionTests {
    @Test func createSkipOptionIsFrozenAndACommandDoesNotInheritTheLaterUIOption() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let tasks = fixture.session
        tasks.createTitle = "Created from the form"
        tasks.createBody = "Draft description"
        tasks.createDraft.allowsSkipping = true
        fixture.port.behavior = .loseReply
        #expect(!tasks.createFromDraft() && tasks.hasPendingWrite)
        tasks.createDraft.allowsSkipping = false
        tasks.createDraft.allowsSkipping = true
        try #require(tasks.invoke(.resolve))
        let saved = try fixture.store.readTarget(.name("Created from the form"))
        #expect(saved.definition.allowsSkipping && saved.occurrence.allowsSkipping)
        #expect(tasks.createDraft.allowsSkipping && tasks.createTitle == "Created from the form" && tasks.createBody == "Draft description")
        let command = "/task create \"Created by command\""
        tasks.commandDraft = command
        try #require(tasks.submitCommand())
        let explicit = try fixture.store.readTarget(.name("Created by command"))
        #expect(!explicit.definition.allowsSkipping && !explicit.occurrence.allowsSkipping && tasks.createDraft.allowsSkipping)
    }

    @Test func aLostStartReplyKeepsLaterInputAndRefreshesFromTheOriginalOccurrence() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let item = try fixture.seed("In progress target"), tasks = fixture.session
        let ref = item.occurrence.reference
        tasks.beginEditing(item)
        fixture.port.behavior = .loseReply
        tasks.commandDraft = "/task start @current"
        #expect(!tasks.submitCommand())
        let pending = try #require(tasks.pendingRequest)
        let stored = try fixture.store.readTask(ref)
        let saved = try #require(stored)
        #expect(saved.occurrence.state == .inProgress && saved.occurrence.facts.map(\.command) == [.start])
        tasks.commandDraft = "Later input in the same field"
        try #require(tasks.invoke(.resolve))
        #expect(tasks.pendingRequest == nil && tasks.commandDraft == "Later input in the same field")
        #expect(tasks.activeEditDraft?.baseline == saved)
        guard case .alreadyCommitted(let receipt) = try fixture.store.commit(pending) else {
            Issue.record("Expected the original start receipt"); return
        }
        #expect(receipt.output == saved)
        #expect(try fixture.store.readTask(ref) == saved)
    }

    @Test func switchingEditorsPreservesInputAndOldCASAfterARealRejection() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A"), b = try fixture.seed("B")
        fixture.session.beginEditing(a)
        let draft = try #require(fixture.session.activeEditDraft)
        draft.title = "unsaved A"; draft.body = "unsaved body"
        fixture.session.beginEditing(b); fixture.session.beginEditing(a)
        #expect(fixture.session.activeEditDraft === draft)
        #expect(draft.title == "unsaved A" && draft.body == "unsaved body")
        let external = try CoreTaskRequests.mutation(.edit, fields: ["title": "external", "body": "external body"],
            item: a, library: fixture.library)
        _ = try fixture.store.commit(.init(reference: fixture.request(), mutation: external))
        #expect(!fixture.session.save(draft))
        #expect(fixture.session.messageKey == "core.tasks.conflict")
        fixture.session.beginEditing(b); fixture.session.beginEditing(a)
        #expect(fixture.session.activeEditDraft === draft)
        #expect(draft.title == "unsaved A" && draft.body == "unsaved body")
        #expect(draft.baseline == a)
        #expect(!fixture.session.prepareToClose())
    }

    @Test func editingAnotherTaskByCommandDoesNotReplaceTheOpenDraft() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A"), b = try fixture.seed("B")
        fixture.session.beginEditing(a)
        let draft = try #require(fixture.session.activeEditDraft)
        draft.title = "A draft"; draft.body = "A body"
        fixture.session.commandDraft = "/task edit \"B\" --title \"B2\" --body \"B text\""
        #expect(fixture.session.submitCommand())
        #expect(try fixture.store.readTask(b.occurrence.reference)?.definition.title == "B2")
        #expect(fixture.session.activeEditDraft === draft)
        #expect(draft.title == "A draft" && draft.body == "A body" && draft.baseline == a)
    }

    @Test func unquotedContextCannotSilentlyBindALiteralTitle() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let literal = try fixture.seed("@selected")
        fixture.session.commandDraft = "/task complete @selected"
        #expect(!fixture.session.submitCommand())
        #expect(try fixture.store.readTask(literal.occurrence.reference)?.occurrence.state == .pending)
        fixture.session.commandDraft = "/task complete \"@selected\""
        #expect(fixture.session.submitCommand())
        #expect(try fixture.store.readTask(literal.occurrence.reference)?.occurrence.state == .completed)
    }

    @Test func qualifiedReferencesResolvePreciselyAndWrongLibraryNeverFallsBackToTitle() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A")
        let object = a.occurrence.reference.task
        let occurrence = "occ:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString)/\(a.occurrence.reference.occurrence.rawValue.uuidString)"
        let literal = try fixture.seed(occurrence)
        fixture.session.commandDraft = "/task complete " + occurrence
        #expect(fixture.session.submitCommand())
        #expect(try fixture.store.readTask(a.occurrence.reference)?.occurrence.state == .completed)
        #expect(try fixture.store.readTask(literal.occurrence.reference)?.occurrence.state == .pending)
        #expect(fixture.session.invoke(.reopen, input: .init(target: a.occurrence.reference)))
        fixture.session.commandDraft = "/task complete id:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString)"
        #expect(fixture.session.submitCommand())
        let wrong = "occ:\(UUID().uuidString)/\(object.object.rawValue.uuidString)/\(a.occurrence.reference.occurrence.rawValue.uuidString)"
        let wrongLiteral = try fixture.seed(wrong)
        fixture.session.commandDraft = "/task complete " + wrong
        #expect(!fixture.session.submitCommand())
        #expect(try fixture.store.readTask(wrongLiteral.occurrence.reference)?.occurrence.state == .pending)
    }

    @Test func lostReplyResolveRebasesOnlyTheSubmittedDraftAndRetainsLaterUTF8Input() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A")
        fixture.session.beginEditing(a)
        let draft = try #require(fixture.session.activeEditDraft)
        draft.title = "\u{00e9}"; draft.body = "submitted body"
        fixture.port.behavior = .loseReply
        #expect(!fixture.session.save(draft))
        #expect(fixture.session.pendingRequest != nil)
        #expect(!fixture.session.prepareToClose())
        draft.title = "e\u{0301}"
        #expect(fixture.session.invoke(.resolve))
        #expect(fixture.session.pendingRequest == nil)
        #expect(fixture.session.activeEditDraft === draft)
        #expect(Array(draft.title.utf8) == Array("e\u{0301}".utf8))
        #expect(Array(draft.baseline.definition.title.utf8) == Array("\u{00e9}".utf8))
        #expect(draft.baseline.definition.reference.revision != a.definition.reference.revision)
        #expect(draft.isDirty)
        #expect(fixture.session.save(draft))
        #expect(fixture.session.activeEditDraft == nil)
        let stored = try fixture.store.readTask(a.occurrence.reference)
        let final = try #require(stored)
        #expect(Array(final.definition.title.utf8) == Array("e\u{0301}".utf8))
    }

    @Test func retryUsesTheSameRequestAndEndsOnlyItsOriginatingEditor() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A"), b = try fixture.seed("B")
        fixture.session.beginEditing(a)
        let draft = try #require(fixture.session.activeEditDraft)
        draft.title = "A saved"; draft.body = "body"
        fixture.port.behavior = .failBeforeCommit
        #expect(!fixture.session.save(draft))
        let pending = try #require(fixture.session.pendingRequest)
        fixture.session.cancelEditing()
        #expect(fixture.session.activeEditDraft === draft)
        fixture.session.beginEditing(b)
        let other = try #require(fixture.session.activeEditDraft)
        #expect(fixture.session.invoke(.retry))
        #expect(fixture.port.requests.last == pending)
        #expect(fixture.session.editDrafts[a.occurrence.reference] == nil)
        #expect(fixture.session.activeEditDraft === other)
        #expect(try fixture.store.readTask(a.occurrence.reference)?.definition.title == "A saved")
        #expect(fixture.session.prepareToClose())
    }

    @Test func composerRecoveryPreservesLaterInputAndNormalCloseExplainsUnsavedState() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        #expect(fixture.session.prepareToClose())
        fixture.session.createTitle = "First"; fixture.session.createBody = "first body"
        fixture.port.behavior = .loseReply
        #expect(!fixture.session.createFromDraft())
        fixture.session.createTitle = "Later"; fixture.session.createBody = "later body"
        #expect(fixture.session.invoke(.resolve))
        #expect(fixture.session.createTitle == "Later" && fixture.session.createBody == "later body")
        #expect(!fixture.session.prepareToClose())
        #expect(fixture.session.messageKey == "core.tasks.unsaved")
        fixture.session.createTitle = ""; fixture.session.createBody = ""
        #expect(fixture.session.prepareToClose())
    }

    @Test func livePagesDoNotLimitAuthoritativeNameLookup() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        for index in 0..<101 { _ = try fixture.seed("Task \(index)") }
        #expect(fixture.session.next != nil)
        let loaded = Set(fixture.session.items.map { $0.occurrence.reference })
        let page = try fixture.store.listTasks(limit: 200, after: nil)
        let item = try #require(page.items.first { !loaded.contains($0.occurrence.reference) })
        fixture.session.commandDraft = "/task complete \"\(item.definition.title)\""
        #expect(fixture.session.submitCommand())
        #expect(try fixture.store.readTask(item.occurrence.reference)?.occurrence.state == .completed)
        #expect(fixture.session.invoke(.more))
        #expect(fixture.session.next == nil)
        #expect(fixture.session.invoke(.complete, input: .init(target: item.occurrence.reference)))
    }

    @Test func commandCloseProtectionPreservesUnsubmittedFailedAndLaterCommands() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        fixture.session.commandDraft = "/task create \"unique\" --body \"unique body\""
        #expect(!fixture.session.prepareToClose())
        #expect(fixture.session.messageKey == "core.tasks.unsaved")
        fixture.session.commandDraft = "/task edit missing --title x --body y"
        #expect(!fixture.session.submitCommand())
        #expect(!fixture.session.prepareToClose())
        fixture.session.commandDraft = "/task create \"first\" --body \"first body\""
        fixture.port.behavior = .loseReply
        #expect(!fixture.session.submitCommand())
        let next = "/task create \"later\" --body \"later body\""
        fixture.session.commandDraft = next
        #expect(fixture.session.invoke(.resolve))
        #expect(fixture.session.commandDraft == next)
        #expect(!fixture.session.prepareToClose())
        #expect(fixture.session.submitCommand())
        #expect(fixture.session.commandDraft.isEmpty)
        #expect(fixture.session.prepareToClose())
        fixture.session.commandDraft = "ordinary search"
        #expect(fixture.session.prepareToClose())
    }
}

@MainActor final class CoreTaskSessionFixture {
    let root: URL
    let library = LibraryID.fresh()
    let store: TemporaryTaskStore
    let port: CoreTaskFaultPort
    let session: CoreTaskSession

    init(withTaskParents: Bool = false, directStore: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-CoreTaskSession-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        store = try TemporaryTaskStore(temporaryRoot: root, scope: .init(library: library))
        port = CoreTaskFaultPort(store)
        let tasks: any TaskAggregatePersistencePort = directStore ? store : port
        session = CoreTaskSession(port: tasks, library: library, taskParentPort: withTaskParents ? store : nil)
        try session.refresh()
    }

    func seed(_ title: String) throws -> TaskAggregateSnapshot {
        let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": title, "body": "body"], item: nil, library: library)
        let request = LocalTaskRequest(reference: request(), mutation: mutation)
        _ = try store.commit(request)
        try session.refresh()
        guard case .create(let snapshot) = mutation else { throw CoreTaskFailure.invalidInput }
        return snapshot
    }

    func request() -> CommitRequestRef { .init(library: library, invocation: .fresh(), request: .fresh()) }
    func close() { try? store.close(); try? FileManager.default.removeItem(at: root) }
}

final class CoreTaskFaultPort: TaskAggregatePersistencePort, @unchecked Sendable {
    enum Behavior { case normal, failBeforeCommit, loseReply, alterTimingReply, wrongCompletionOutcome }
    private let lock = NSRecursiveLock()
    private let store: TemporaryTaskStore
    private var configured: Behavior = .normal
    private var recorded: [LocalTaskRequest] = []
    private var reads: [TaskTargetLookup] = []
    private var nextTargetRead: (() throws -> Void)?
    private var plannedOverride: TaskPlanDayPage?
    var plannedPageOverride: TaskPlanDayPage? {
        get { lock.withLock { plannedOverride } }
        set { lock.withLock { plannedOverride = newValue } }
    }
    var behavior: Behavior {
        get { lock.lock(); defer { lock.unlock() }; return configured }
        set { lock.lock(); defer { lock.unlock() }; configured = newValue }
    }
    var requests: [LocalTaskRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    var targetReads: [TaskTargetLookup] { lock.lock(); defer { lock.unlock() }; return reads }
    func afterNextTargetRead(_ action: @escaping () throws -> Void) {
        lock.lock(); defer { lock.unlock() }; nextTargetRead = action
    }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(reference) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot {
        lock.lock(); reads.append(lookup); lock.unlock()
        let snapshot = try store.readTarget(lookup)
        lock.lock(); let action = nextTargetRead; nextTargetRead = nil; lock.unlock()
        try action?()
        return snapshot
    }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func listTasks(plannedOn query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor?) throws -> TaskPlanDayPage {
        try plannedPageOverride ?? store.listTasks(plannedOn: query, limit: limit, after: after)
    }
    func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(request) }
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        lock.lock(); defer { lock.unlock() }
        recorded.append(request)
        let selected = configured; configured = .normal
        if selected == .failBeforeCommit { throw TaskPersistenceError.unavailable }
        let outcome = try store.commit(request)
        if selected == .wrongCompletionOutcome, case .committed(let receipt) = outcome {
            return .noChange(.init(request: receipt.request, output: receipt.output))
        }
        if selected == .alterTimingReply, case .committed(let receipt) = outcome {
            let saved = receipt.output, original = saved.occurrence.snapshot
            let reminder = try Instant(Date(timeIntervalSinceReferenceDate: 500))
            let timing = OccurrenceTiming(plan: original.timing.plan, deadline: original.timing.deadline, reminders: [reminder])
            let forged = try TaskOccurrence(restoring: .init(reference: original.reference, definitionRevision: original.definitionRevision,
                allowsSkipping: original.allowsSkipping, revision: original.revision, timing: timing, state: original.state, facts: original.facts))
            let output = try TaskAggregateSnapshot(definition: saved.definition, occurrence: forged, document: saved.document)
            return .committed(.init(request: receipt.request, commit: receipt.commit, output: output))
        }
        return selected == .loseReply ? .indeterminate(request.reference) : outcome
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable
final class CoreTaskRecyclingSession {
    private struct Pending {
        let request: TaskLifecycleRequest
        let baseline: TaskDefinitionContent
        let command: CoreCommandSubmission?
    }

    private var port: (any TaskRecyclingPort)?
    private var pending: Pending?
    private(set) var showingRecycled = false
    private(set) var held: Set<ObjectRef> = []
    private(set) var items: [TaskDefinitionPage.Candidate] = []
    private(set) var next: TaskDefinitionCursor?
    private(set) var scopeRevision = UUID()
    @ObservationIgnored var present: ((TaskDefinitionContent) -> Void)?
    @ObservationIgnored var lifecycleChanged: ((ObjectRef, Bool) -> Void)?

    init(_ port: any TaskAggregatePersistencePort) { self.port = port as? any TaskRecyclingPort }

    var isAvailable: Bool { port != nil }
    var hasPending: Bool { pending != nil }
    var hasHeldDrafts: Bool { !held.isEmpty }
    func holds(_ object: ObjectRef) -> Bool { held.contains(object) }
    func hold(_ object: ObjectRef) { held.insert(object) }
    func clear(_ object: ObjectRef) { held.remove(object) }

    func replace(_ replacement: any TaskAggregatePersistencePort) {
        port = replacement as? any TaskRecyclingPort
        showActive()
    }

    func showActive() {
        showingRecycled = false
        items = []
        next = nil
        scopeRevision = UUID()
    }

    func showRecycled(more: Bool = false, library: LibraryID) throws {
        guard let port, !more || showingRecycled && next != nil else { throw CoreTaskFailure.invalidInput }
        let page = try port.listRecycledTaskDefinitions(limit: 100, after: more ? next : nil)
        let combined = (more ? items : []) + page.items
        guard page.items.count <= 100, !more || page.next != next,
              Set(combined.map(\.definition.reference.object)).count == combined.count,
              page.items.allSatisfy({
                  $0.definition.isRecycled && $0.definition.reference.object.library == library &&
                      $0.content.object == $0.definition.reference.object
              }) else { throw CoreTaskFailure.invalidInput }
        if !more { scopeRevision = UUID() }
        items = combined
        next = page.next
        showingRecycled = true
    }

    func archived(_ lookup: TaskTargetLookup, library: LibraryID) throws -> TaskDefinitionContent {
        guard let port else { throw CoreTaskFailure.invalidInput }
        let current = try port.readRecycledTaskDefinition(lookup)
        let object = current.definition.reference.object
        guard object.library == library, current.definition.isRecycled else { throw CoreTaskFailure.invalidInput }
        switch lookup {
        case .definition(let expected): guard expected == object else { throw CoreTaskFailure.invalidInput }
        case .name(let expected): guard expected == current.definition.title else { throw CoreTaskFailure.invalidInput }
        case .occurrence: throw CoreTaskFailure.invalidInput
        }
        return current
    }

    func execute(_ operation: CoreTaskOperation, input: CoreTaskActionInput, session: CoreTaskSession) throws {
        guard session.documentEditingAvailable else { throw CoreTaskFailure.invalidInput }
        switch operation {
        case .recycle, .restore:
            try change(operation == .recycle, input, session: session)
        case .inspectRecycled:
            guard let expected = input.expectedDefinition else { throw CoreTaskFailure.invalidInput }
            try inspect(expected, session: session, beforePresent: input.beforeLifecycleAction)
        case .recycledList, .recycledMore:
            try showRecycled(more: operation == .recycledMore, library: session.library)
            if operation == .recycledList { session.revealTasks?() }
        default: throw CoreTaskFailure.invalidInput
        }
    }

    private func inspect(_ expected: ObjectRevisionRef, session: CoreTaskSession, beforePresent: (() throws -> Void)?) throws {
        guard let port, let present, expected.object.library == session.library else { throw CoreTaskFailure.invalidInput }
        let generation = session.documentPortGeneration
        let value = try port.inspectRecycledTaskDefinition(expected)
        guard session.documentEditingAvailable, generation == session.documentPortGeneration else { throw CoreTaskFailure.invalidInput }
        guard value.definition.reference == expected, value.definition.isRecycled else { throw CoreTaskFailure.invalidInput }
        try beforePresent?()
        present(value)
        session.reportFeedback("core.task.recycled.inspected")
    }

    func change(_ recycled: Bool, _ input: CoreTaskActionInput, session: CoreTaskSession) throws {
        guard let port, !session.hasPendingWrite, let expected = input.expectedDefinition, expected.object.library == session.library else {
            throw CoreTaskFailure.invalidInput
        }
        if recycled && session.hasDirtyLifecycleTarget(expected.object) { throw CoreContentFailure.dirtyDraft }
        let generation = session.documentPortGeneration, command = input.origin?.commandSubmission
        let current = try recycled ? session.definitions.read(.definition(expected.object), library: session.library)
            : port.inspectRecycledTaskDefinition(expected)
        guard session.documentEditingAvailable, generation == session.documentPortGeneration, !session.hasPendingWrite,
              command.map(session.commandBuffer.matches) ?? true else { throw CoreTaskFailure.invalidInput }
        if recycled && session.hasDirtyLifecycleTarget(expected.object) { throw CoreContentFailure.dirtyDraft }
        guard current.definition.reference == expected, current.definition.isRecycled != recycled else { throw CoreTaskFailure.invalidInput }
        try input.beforeLifecycleAction?()
        let now = try Instant(.now)
        if let prior = current.definition.lifecycle, now < prior.effectiveAt {
            session.reportFeedback("core.task.recycled.clockConflict")
            throw CoreTaskFailure.reportedFailure
        }
        let request = TaskLifecycleRequest(reference: .init(library: session.library, invocation: .fresh(), request: .fresh()),
            expected: expected, revision: .fresh(), recycled: recycled, effectiveAt: now)
        pending = .init(request: request, baseline: current, command: input.origin?.commandSubmission)
        try accept(port.commitTaskLifecycle(request), session: session)
    }

    func recover(retry: Bool, session: CoreTaskSession) throws {
        guard let pending, let port else { throw CoreTaskFailure.invalidInput }
        if let result = try port.resolveTaskLifecycle(pending.request.reference) { try accept(result, session: session) }
        else if retry {
            if pending.request.recycled && session.hasDirtyLifecycleTarget(pending.request.expected.object) {
                throw CoreContentFailure.dirtyDraft
            }
            try accept(port.commitTaskLifecycle(pending.request), session: session)
        } else { throw CoreTaskFailure.unresolvedRequest }
    }

    private func accept(_ outcome: CommitOutcome<TaskDefinitionContent>, session: CoreTaskSession) throws {
        guard let pending else { throw CoreTaskFailure.unresolvedRequest }
        let receipt: CommitReceipt<TaskDefinitionContent>
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): receipt = value
        case .rejected:
            self.pending = nil
            session.reportFeedback("core.tasks.conflict")
            throw CoreTaskFailure.rejected
        case .noChange, .indeterminate: throw CoreTaskFailure.unresolvedRequest
        }
        guard receipt.request == pending.request.reference, pending.request.accepts(receipt.output, from: pending.baseline) else {
            throw CoreTaskFailure.unresolvedRequest
        }
        session.onConfirmedContentChange?()
        self.pending = nil
        if let command = pending.command { session.commandBuffer.acknowledge(command) }
        let object = pending.request.expected.object
        _ = session.refreshLifecycleAfterReceipt(object, witness: receipt.output.definition.lifecycle?.revision)
        if showingRecycled {
            do { try showRecycled(library: session.library) }
            catch { session.reportFeedback("core.tasks.savedRefreshFailed"); return }
        }
        do { try session.refresh() }
        catch { session.reportFeedback("core.tasks.savedRefreshFailed"); return }
        session.reportFeedback(pending.request.recycled ? "core.task.recycled.done" : "core.task.recycled.restored")
    }
}

struct CoreTaskRetainedDraftTicket {
    let id: UUID
    let generation: CoreTaskDraftGeneration
    let port: UUID
}

extension CoreTaskSession {
    func hasDirtyLifecycleTarget(_ object: ObjectRef) -> Bool {
        recycling.holds(object) || definitions.hasDirtyDraft(object) ||
            reminderDrafts.contains { $0.key.task == object && $0.value.isDirty }
    }

    func refreshSelectedTaskLifecycle() {
        guard recycling.isAvailable, !hasPendingWrite, let draft = activeSharedDraft else { return }
        _ = refreshLifecycleAfterReceipt(draft.object, witness: draft.baseline.definition.lifecycle?.revision, reportIssue: true)
    }

    @discardableResult
    func refreshLifecycleAfterReceipt(_ object: ObjectRef, witness: ObjectRevision?, reportIssue: Bool = false) -> TaskDefinitionContent? {
        let issue: String
        if let current = try? definitions.read(.definition(object), library: library) {
            recycling.lifecycleChanged?(object, true)
            if current.definition.lifecycle?.revision == witness { return current }
            recycling.lifecycleChanged?(object, false)
            issue = "core.task.lifecycle.changed"
        } else {
            let archived = try? recycling.archived(.definition(object), library: library)
            recycling.lifecycleChanged?(object, false)
            issue = archived == nil ? "core.task.lifecycle.unknown" : "core.task.recycled.unavailable"
        }
        for (reference, draft) in reminderDrafts where reference.task == object && draft.isDirty {
            draft.lifecycleHeld = true
        }
        if let draft = definitions.drafts[object], draft.isDirty || draft.document.pending != nil {
            recycling.hold(object)
        } else {
            dismissLifecycleDraft(object)
        }
        if reportIssue { reportFeedback(issue) }
        return nil
    }

    func finishUnusableDraft(_ draft: CoreTaskSharedDraft, submission: CoreDocumentSubmission, generation: CoreTaskDraftGeneration) {
        let later = draft.generation != generation
        draft.document.rejected(submission)
        if later { recycling.hold(draft.object) }
        else {
            recycling.clear(draft.object)
            dismissLifecycleDraft(draft.object)
        }
    }

    func discardHeldDraft(_ object: ObjectRef, input: CoreTaskActionInput) throws {
        guard !hasPendingWrite, recycling.holds(object), let draft = definitions.drafts[object] else {
            throw CoreTaskFailure.invalidInput
        }
        if let ticket = input.retainedDraft {
            guard ticket.id == draft.id, ticket.generation == draft.generation, ticket.port == documentPortGeneration else {
                throw CoreTaskFailure.invalidInput
            }
        } else {
            guard let command = input.origin?.commandSubmission, commandBuffer.matches(command) else { throw CoreTaskFailure.invalidInput }
        }
        recycling.clear(object)
        dismissLifecycleDraft(object)
    }

    private func dismissLifecycleDraft(_ object: ObjectRef) {
        definitions.removeDraft(object)
        editDrafts = editDrafts.filter { $0.key.task != object }
        if editing?.task == object { editing = nil; taskParents.clear() }
        if definitionEditing == object { definitionEditing = nil }
    }
}

extension LocalTaskMutation {
    var isTaskCreation: Bool { if case .create = self { true } else { false } }
}

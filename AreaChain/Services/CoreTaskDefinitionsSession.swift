import ApplicationCore
import CoreContracts
import Domain
import Observation

@MainActor @Observable
final class CoreTaskDefinitionsSession {
    private struct Pending {
        let request: TaskDefinitionRequest
        let baseline: TaskDefinitionContent
        let submission: CoreDocumentSubmission?
        let draft: CoreTaskSharedDraft?
        let command: CoreCommandSubmission?
        let generation: CoreTaskDraftGeneration?
        let filterSelection: TaskListFilterSelection?
        let derived: TaskRecurrenceSelection?
    }

    private var port: (any TaskDefinitionContentPort)?
    private var pending: Pending?
    private(set) var drafts: [ObjectRef: CoreTaskSharedDraft] = [:]
    private(set) var candidates: [TaskDefinitionPage.Candidate] = []
    private(set) var next: TaskDefinitionCursor?

    init(_ port: any TaskAggregatePersistencePort) { self.port = port as? any TaskDefinitionContentPort }

    var isAvailable: Bool { port != nil }
    var hasPending: Bool { pending != nil }
    func hasPending(for object: ObjectRef) -> Bool { pending?.request.edit.expected.object == object }
    var hasUnsubmittedContent: Bool { drafts.values.contains { $0.isDirty || $0.document.pending != nil } }

    func replace(_ port: any TaskAggregatePersistencePort) {
        self.port = port as? any TaskDefinitionContentPort
        candidates = []; next = nil
    }

    func read(_ lookup: TaskTargetLookup, library: LibraryID) throws -> TaskDefinitionContent {
        guard let port else { throw CoreTaskFailure.invalidInput }
        let value = try port.readTaskDefinitionContent(lookup)
        let object = value.definition.reference.object
        guard !value.definition.isRecycled, object.library == library else { throw CoreTaskFailure.invalidInput }
        switch lookup {
        case .definition(let expected): guard object == expected else { throw CoreTaskFailure.invalidInput }
        case .occurrence(let expected): guard object == expected.task else { throw CoreTaskFailure.invalidInput }
        case .name(let expected): guard value.definition.title == expected else { throw CoreTaskFailure.invalidInput }
        }
        return value
    }

    func load(more: Bool, library: LibraryID) throws {
        guard let port else { throw CoreTaskFailure.invalidInput }
        if more, next == nil { return }
        let page = try port.listTaskDefinitions(limit: 100, after: more ? next : nil)
        let prior = more ? candidates : []
        let objects = (prior + page.items).map { $0.definition.reference.object }
        guard Set(objects).count == objects.count, page.items.count <= 100,
              page.items.allSatisfy({ $0.definition.reference.object.library == library && $0.content.object == $0.definition.reference.object }),
              !(more && next == page.next) else { throw CoreTaskFailure.invalidInput }
        candidates = prior + page.items
        next = page.next
    }

    func draft(_ content: TaskDefinitionContent) -> CoreTaskSharedDraft {
        let object = content.definition.reference.object
        if let draft = drafts[object] { draft.refresh(content); return draft }
        let draft = CoreTaskSharedDraft(content)
        drafts[object] = draft
        return draft
    }

    func removeDraft(_ object: ObjectRef) { drafts.removeValue(forKey: object) }

    func hasDirtyDraft(_ object: ObjectRef) -> Bool {
        guard let draft = drafts[object] else { return false }
        return draft.isDirty || draft.document.pending != nil
    }

    func write(_ input: CoreTaskActionInput, draft: CoreTaskSharedDraft? = nil, session: CoreTaskSession) throws {
        guard session.documentEditingAvailable, pending == nil, let port, let baseline = draft?.baseline ?? input.definitionContent else {
            throw CoreTaskFailure.invalidInput
        }
        let object = baseline.definition.reference.object
        guard !session.recycling.holds(object), draft != nil || !hasDirtyDraft(object) else { throw CoreContentFailure.dirtyDraft }
        guard draft?.rejectedPlainText == nil else { throw CoreContentFailure.invalidTarget }
        let title = draft?.title ?? input.fields["title"]
        let priority = input.fields["priority"].flatMap(TaskPriority.init(rawValue:))
        let submission = try draft?.document.prepareSubmission()
        let edits = try ((submission ?? input.documentSubmission)?.edits
            ?? input.fields["body"].map { try CorePlainTextDocumentInput.edits($0, in: baseline.document) }) ?? []
        let context = (submission ?? input.documentSubmission)?.context
            ?? .init(owner: baseline.document.owner, expectedRevision: baseline.document.revision, newRevision: .fresh())
        let reference = CommitRequestRef(library: session.library, invocation: .fresh(), request: .fresh())
        let request = TaskDefinitionRequest(reference: reference, edit: .init(expected: baseline.definition.reference,
            newRevision: .fresh(), title: title, priority: priority, documentContext: context, documentEdits: edits))
        let command = input.commandSubmission ?? input.origin?.commandSubmission
        guard input.filterSelection == nil || port is any TaskDefinitionFilteredPriorityPort else { throw CoreTaskFailure.invalidInput }
        let intent = Pending(request: request, baseline: baseline, submission: submission, draft: draft, command: command,
            generation: draft?.generation, filterSelection: input.filterSelection, derived: input.recurrenceTarget)
        pending = intent
        try accept(commit(intent, via: port), session: session)
    }

    func recover(retry: Bool, session: CoreTaskSession) throws {
        guard let pending, let port else { throw CoreTaskFailure.invalidInput }
        if let outcome = try port.resolveTaskDefinition(pending.request.reference) {
            try accept(outcome, session: session)
        } else if retry {
            if pending.filterSelection != nil, hasDirtyDraft(pending.request.edit.expected.object) {
                throw CoreContentFailure.dirtyDraft
            }
            try accept(commit(pending, via: port), session: session)
        }
        else { throw CoreTaskFailure.unresolvedRequest }
    }

    private func commit(_ intent: Pending, via port: any TaskDefinitionContentPort) throws -> CommitOutcome<TaskDefinitionContent> {
        guard let selection = intent.filterSelection else { return try port.commitTaskDefinition(intent.request) }
        guard let filtered = port as? any TaskDefinitionFilteredPriorityPort else { throw CoreTaskFailure.unresolvedRequest }
        return try filtered.commitTaskDefinitionPriority(intent.request, requiring: selection, derived: intent.derived)
    }

    private func accept(_ outcome: CommitOutcome<TaskDefinitionContent>, session: CoreTaskSession) throws {
        guard let pending else { throw CoreTaskFailure.unresolvedRequest }
        let output: TaskDefinitionContent
        let changed: Bool
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value):
            guard value.request == pending.request.reference else { throw CoreTaskFailure.unresolvedRequest }
            output = value.output; changed = true
        case .noChange(let value):
            guard value.request == pending.request.reference else { throw CoreTaskFailure.unresolvedRequest }
            output = value.output; changed = false
        case .rejected:
            if let submission = pending.submission { pending.draft?.document.rejected(submission) }
            self.pending = nil
            session.reportFeedback("core.tasks.conflict")
            throw CoreTaskFailure.rejected
        case .indeterminate: throw CoreTaskFailure.unresolvedRequest
        }
        guard try pending.baseline.applying(pending.request.edit) == output, changed == (pending.baseline != output) else {
            throw CoreTaskFailure.unresolvedRequest
        }
        if changed { session.onConfirmedContentChange?() }
        let object = output.definition.reference.object
        let latest: TaskDefinitionContent
        if session.recycling.isAvailable {
            guard let current = session.refreshLifecycleAfterReceipt(object, witness: output.definition.lifecycle?.revision) else {
                if let draft = pending.draft, let submission = pending.submission, let generation = pending.generation {
                    session.finishUnusableDraft(draft, submission: submission, generation: generation)
                }
                self.pending = nil
                if let command = pending.command { session.commandBuffer.acknowledge(command) }
                try? session.refresh()
                session.reportFeedback("core.tasks.savedRefreshFailed")
                return
            }
            latest = current
        } else {
            latest = try read(.definition(object), library: session.library)
        }
        if let draft = pending.draft, let submission = pending.submission {
            try draft.acknowledge(output, submission: submission)
            if let title = pending.request.edit.title, draft.title.utf8.elementsEqual(title.utf8) { draft.title = output.definition.title }
        }
        drafts[output.definition.reference.object]?.refresh(latest)
        self.pending = nil
        if let command = pending.command { session.commandBuffer.acknowledge(command) }
        let refreshed = session.refreshAfterDefinitionChange(output.definition.reference.object)
        session.reportFeedback(refreshed ? "core.tasks.saved" : "core.tasks.savedRefreshFailed")
    }
}

extension CoreTaskDraftOrigin {
    var commandSubmission: CoreCommandSubmission? {
        if case .command(_, let value) = self { return value }
        return nil
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

/// 草稿属于事项会话；正文与记录复用同一结构化编辑会话，不持有第二份单段文本模型。
@MainActor @Observable
final class CoreTaskEditDraft {
    let id = UUID()
    private(set) var baseline: TaskAggregateSnapshot
    let shared: CoreTaskSharedDraft
    var title: String { get { shared.title } set { shared.title = newValue } }
    var document: CoreDocumentEditorSession { shared.document }
    var rejectedPlainText: String? { shared.rejectedPlainText }
    let reminderDraft: CoreTaskReminderDraft

    init(_ snapshot: TaskAggregateSnapshot, reminderDraft: CoreTaskReminderDraft? = nil, shared: CoreTaskSharedDraft? = nil) {
        self.reminderDraft = reminderDraft ?? CoreTaskReminderDraft()
        baseline = snapshot
        self.shared = shared ?? CoreTaskSharedDraft(snapshot)
    }

    var body: String {
        get { shared.body }
        set { shared.body = newValue }
    }

    var isDirty: Bool { shared.isDirty }

    func acknowledge(_ snapshot: TaskAggregateSnapshot, submission: CoreDocumentSubmission) throws {
        try shared.acknowledge(.init(definition: snapshot.definition, document: snapshot.document), submission: submission)
        baseline = snapshot
    }

    static func text(_ snapshot: TaskAggregateSnapshot) -> String { CoreTaskSharedDraft.text(snapshot.document) }
}

@MainActor @Observable
final class CoreTaskSharedDraft {
    let id = UUID()
    private(set) var baseline: TaskDefinitionContent
    var title: String { didSet { titleGeneration = UUID() } }
    private(set) var titleGeneration = UUID()
    var generation: CoreTaskDraftGeneration {
        .init(title: titleGeneration, document: document.editGeneration)
    }
    private(set) var document: CoreDocumentEditorSession
    private(set) var rejectedPlainText: String?

    init(_ content: TaskDefinitionContent) {
        baseline = content; title = content.definition.title
        document = CoreDocumentEditorSession(content.document)
    }

    convenience init(_ snapshot: TaskAggregateSnapshot) {
        self.init(snapshot.sharedDefinitionContent)
    }

    var object: ObjectRef { baseline.definition.reference.object }
    var isDirty: Bool { !title.utf8.elementsEqual(baseline.definition.title.utf8) || document.isDirty || rejectedPlainText != nil }

    var body: String {
        get { rejectedPlainText ?? Self.text(document.document) }
        set {
            do { try document.stage(CorePlainTextDocumentInput.edits(newValue, in: document.document)); rejectedPlainText = nil }
            catch { rejectedPlainText = newValue }
        }
    }

    func acknowledge(_ content: TaskDefinitionContent, submission: CoreDocumentSubmission) throws {
        try document.acknowledge(submission, saved: content.document)
        baseline = content
    }

    func refresh(_ content: TaskDefinitionContent) {
        guard !isDirty, document.pending == nil, baseline != content else { return }
        if baseline.document != content.document { document = CoreDocumentEditorSession(content.document) }
        baseline = content; title = content.definition.title
    }

    func discardContent() {
        guard document.pending == nil else { return }
        title = baseline.definition.title
        document = CoreDocumentEditorSession(baseline.document)
        rejectedPlainText = nil
    }

    static func text(_ document: ContentDocument) -> String {
        guard document.blocks.count == 1, let block = document.blocks.first, case .paragraph(let text) = block.content else { return "" }
        return text
    }
}

struct CoreTaskDraftGeneration: Equatable {
    let title: UUID
    let document: UUID
}

struct CoreTaskDetailTicket {
    let snapshot: TaskAggregateSnapshot
    let selection: UUID
    private let draft: UUID
    private let port: UUID
    private let navigation: WorkspaceNavigation?
    private let page: UUID?

    @MainActor init(_ draft: CoreTaskEditDraft, in session: CoreTaskSession, navigation: WorkspaceNavigation? = nil) {
        snapshot = draft.baseline
        self.draft = draft.id
        selection = session.editorSelectionGeneration
        port = session.documentPortGeneration
        self.navigation = navigation
        page = navigation?.tabGeneration
    }

    @MainActor func currentDraft(in session: CoreTaskSession) -> CoreTaskEditDraft? {
        guard let active = session.activeEditDraft, active.id == draft, !session.recycling.holds(active.shared.object),
              session.editorSelectionGeneration == selection, session.documentPortGeneration == port,
              navigation?.tabGeneration == page else { return nil }
        return active
    }
}

@MainActor struct CoreTaskSharedTicket {
    let content: TaskDefinitionContent
    private let draft: CoreTaskSharedDraft
    private let selection: UUID
    private let port: UUID
    private let navigation: WorkspaceNavigation?
    private let page: UUID?

    init(_ draft: CoreTaskSharedDraft, in session: CoreTaskSession, navigation: WorkspaceNavigation?) {
        self.draft = draft; content = draft.baseline
        selection = session.editorSelectionGeneration; port = session.documentPortGeneration
        self.navigation = navigation; page = navigation?.tabGeneration
    }

    func matches(in session: CoreTaskSession) -> Bool {
        session.documentEditingAvailable && !session.recycling.holds(draft.object) && session.activeSharedDraft === draft &&
            session.editorSelectionGeneration == selection &&
            session.documentPortGeneration == port && navigation?.tabGeneration == page && draft.baseline == content
    }
}

enum CoreTaskDraftOrigin {
    case composer(CoreTaskCreateSubmission)
    case editor(reference: OccurrenceRef, id: UUID, title: String, document: CoreDocumentSubmission)
    case reminder(CoreTaskReminderSubmission)
    case command(source: String, submission: CoreCommandSubmission? = nil)
}

struct CoreTaskActionInput {
    var filterSelection: TaskListFilterSelection?
    var beforeLifecycleAction: (() throws -> Void)?
    var relationshipTicket: CoreTaskParentSession.RelationshipTicket?
    var fields: [String: String] = [:]
    var reminders: [Instant]?
    var listScope: CoreTaskListScope = .tasks
    var target: OccurrenceRef?
    var recurrenceTarget: TaskRecurrenceSelection?
    var recurrenceLookup: TaskTargetLookup?
    var snapshot: TaskAggregateSnapshot?
    var expectedDefinition: ObjectRevisionRef?
    var expectedOccurrenceRevision: ObjectRevision?
    var planBrowseOpening: TaskRecurrencePlanItem?
    var quadrantPriorityItem: TaskRecurrencePlanItem?
    var definitionContent: TaskDefinitionContent?
    var definitionDraft: ObjectRef?
    var parent: ObjectRef?
    var parentLifecycle: ObjectRevision?
    var documentSubmission: CoreDocumentSubmission?
    var commandSubmission: CoreCommandSubmission?
    var origin: CoreTaskDraftOrigin?
    var reminderDiscard: CoreTaskReminderDiscardTicket?
    var retainedDraft: CoreTaskRetainedDraftTicket?
}

extension CoreTaskSession {
    func finishCommand(_ origin: CoreTaskDraftOrigin?) {
        if case .command(_, let submission) = origin, let submission { commandBuffer.acknowledge(submission) }
    }

    func hasPendingSharedContent(for object: ObjectRef) -> Bool {
        pendingRequest?.mutation.target.task == object || definitions.hasPending(for: object)
    }

    var editableSharedDrafts: [ObjectRef: CoreTaskSharedDraft] {
        guard documentEditingAvailable else { return [:] }
        let attached = Set(editDrafts.keys.map(\.task))
        return definitions.drafts.filter { object, draft in
            !recycling.holds(object) &&
                (definitionEditing == object || attached.contains(object) || draft.isDirty || draft.document.pending != nil)
        }
    }

    func allowsHistoryChange(_ reference: OccurrenceRef) -> Bool {
        !hasPendingWrite && !definitions.hasDirtyDraft(reference.task)
    }

    func refreshAfterHistory(_ reference: OccurrenceRef, allExecutionDrafts: Bool = false) -> Bool {
        do {
            try refresh()
            if allExecutionDrafts { try refreshDefinitionDrafts(reference.task) } else { try refreshCleanDraft(reference) }
            return true
        } catch { return false }
    }

    func refreshDefinitionDrafts(_ object: ObjectRef) throws {
        for reference in editDrafts.keys.filter({ $0.task == object }) { try refreshCleanDraft(reference) }
    }
}

extension CoreTaskDraftOrigin {
    func ownsDraft(_ occurrence: OccurrenceRef?) -> Bool {
        switch self {
        case .editor(let reference, _, _, _): reference == occurrence
        case .reminder(let submitted): submitted.occurrence == occurrence
        case .composer, .command: false
        }
    }
}

extension CoreTaskSession {
    func openTaskEditor(_ input: CoreTaskActionInput) throws {
        guard documentEditingAvailable else { throw CoreTaskFailure.invalidInput }
        if let content = input.definitionContent {
            let reference = content.definition.reference
            let current = try definitions.read(.definition(reference.object), library: library)
            guard !recycling.holds(reference.object), current == content,
                  input.expectedDefinition.map({ $0 == reference }) ?? true else { throw CoreTaskFailure.invalidInput }
            try input.beforeLifecycleAction?()
            calendar.returnedFrom = nil; quadrant.returnedFrom = nil; taskCatalog.returnedFrom = nil
            beginDefinitionEditing(current); revealTasks?()
            return
        }
        guard let item = input.snapshot else { throw CoreTaskFailure.invalidInput }
        let current: TaskAggregateSnapshot
        if case .command = input.origin { current = item }
        else {
            let result = Result { try readTarget(.occurrence(item.occurrence.reference)) }
            if let ticket = input.relationshipTicket, !taskParents.matches(ticket, session: self) {
                throw CoreTaskFailure.reportedFailure
            }
            current = try result.get()
        }
        guard !recycling.holds(current.definition.reference.object),
              current.definition.lifecycle?.revision == item.definition.lifecycle?.revision,
              input.expectedDefinition.map({ $0 == current.definition.reference }) ?? true,
              input.expectedOccurrenceRevision.map({ $0 == current.occurrence.revision }) ?? true else { throw CoreTaskFailure.invalidInput }
        try input.beforeLifecycleAction?()
        calendar.returnedFrom = nil; quadrant.returnedFrom = nil; taskCatalog.returnedFrom = nil
        beginEditing(current); revealTasks?()
    }

    func saveTaskEditor(_ input: CoreTaskActionInput) throws {
        guard documentEditingAvailable else { throw CoreTaskFailure.invalidInput }
        if let object = input.definitionDraft {
            guard !hasPendingWrite, let draft = editableSharedDrafts[object] else { throw CoreTaskFailure.invalidInput }
            try definitions.write(input, draft: draft, session: self)
            return
        }
        guard let ref = input.target, let draft = editDrafts[ref] else { throw CoreTaskFailure.invalidInput }
        guard save(draft, command: input.origin?.commandSubmission) else { throw CoreTaskFailure.reportedFailure }
    }

    var hasUnsubmittedDraft: Bool {
        createDraft.isDirty || definitions.hasUnsubmittedContent || recycling.hasHeldDrafts ||
            reminderDrafts.values.contains { $0.isDirty }
    }

    func prepareToClose(durableImageCommand: CoreImageEditCloseProof? = nil, libraryCloseCommand: CoreCommandSubmission? = nil,
                        durablePipelineCommand: CoreCommandSubmission? = nil) -> Bool {
        guard !hasPendingWrite else { reportFeedback("core.tasks.uncertain"); return false }
        let command = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittingClose = libraryCloseCommand.map {
            commandBuffer.matches($0) && (OrdinaryLibraryOperation.isCloseCommand($0.source) ||
                OrdinaryApplicationQuitAction.isRegisteredCommand($0.source, in: registry))
        } == true
        guard !hasUnsubmittedDraft,
              !command.hasPrefix("/") || command == "/" || submittingClose || durablePipelineCommand.map(commandBuffer.matches) == true ||
                durableImageCommand?.matches(commandBuffer, library: library) == true else {
            reportFeedback("core.tasks.unsaved"); return false
        }
        return true
    }

    func refreshAfterDefinitionChange(_ object: ObjectRef) -> Bool {
        do {
            let content = try definitions.read(.definition(object), library: library)
            try synchronizeSharedContent(content)
            return true
        } catch { return false }
    }

    func synchronizeSharedContent(_ content: TaskDefinitionContent) throws {
        let object = content.definition.reference.object
        if !recycling.holds(object) { definitions.drafts[object]?.refresh(content) }
        try refreshDefinitionDrafts(object)
        try refresh()
    }
}

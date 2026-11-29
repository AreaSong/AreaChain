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
    var title: String
    let document: CoreDocumentEditorSession
    private(set) var rejectedPlainText: String?
    let reminderDraft: CoreTaskReminderDraft

    init(_ snapshot: TaskAggregateSnapshot, reminderDraft: CoreTaskReminderDraft? = nil) {
        self.reminderDraft = reminderDraft ?? CoreTaskReminderDraft()
        baseline = snapshot; title = snapshot.definition.title
        document = CoreDocumentEditorSession(snapshot.document)
    }

    /// 旧简单输入适配仍无损拒绝富正文；实际结构编辑器直接操作document。
    var body: String {
        get { rejectedPlainText ?? Self.text(document.document) }
        set {
            do { try document.stage(CorePlainTextDocumentInput.edits(newValue, in: document.document)); rejectedPlainText = nil }
            catch { rejectedPlainText = newValue }
        }
    }

    var isDirty: Bool {
        !title.utf8.elementsEqual(baseline.definition.title.utf8) || document.isDirty || rejectedPlainText != nil
    }

    func acknowledge(_ snapshot: TaskAggregateSnapshot, submission: CoreDocumentSubmission) throws {
        try document.acknowledge(submission, saved: snapshot.document)
        baseline = snapshot
    }

    static func text(_ snapshot: TaskAggregateSnapshot) -> String { text(snapshot.document) }
    private static func text(_ document: ContentDocument) -> String {
        guard document.blocks.count == 1, let block = document.blocks.first, case .paragraph(let text) = block.content else { return "" }
        return text
    }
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
        guard let active = session.activeEditDraft, active.id == draft,
              session.editorSelectionGeneration == selection, session.documentPortGeneration == port,
              navigation?.tabGeneration == page else { return nil }
        return active
    }
}

enum CoreTaskDraftOrigin {
    case composer(title: String, body: String)
    case editor(reference: OccurrenceRef, id: UUID, title: String, document: CoreDocumentSubmission)
    case reminder(CoreTaskReminderSubmission)
    case command(source: String, submission: CoreCommandSubmission? = nil)
}

struct CoreTaskActionInput {
    var fields: [String: String] = [:]
    var reminders: [Instant]?
    var listScope: CoreTaskListScope = .tasks
    var target: OccurrenceRef?
    var recurrenceTarget: TaskRecurrenceSelection?
    var recurrenceLookup: TaskTargetLookup?
    var snapshot: TaskAggregateSnapshot?
    var expectedDefinition: ObjectRevisionRef?
    var parent: ObjectRef?
    var documentSubmission: CoreDocumentSubmission?
    var commandSubmission: CoreCommandSubmission?
    var origin: CoreTaskDraftOrigin?
}

extension CoreTaskSession {
    func allowsHistoryChange(_ reference: OccurrenceRef) -> Bool {
        !hasPendingWrite && editDrafts[reference]?.isDirty != true && editDrafts[reference]?.document.pending == nil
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

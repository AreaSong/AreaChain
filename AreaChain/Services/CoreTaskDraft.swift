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

    init(_ snapshot: TaskAggregateSnapshot) {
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

enum CoreTaskDraftOrigin {
    case composer(title: String, body: String)
    case editor(reference: OccurrenceRef, id: UUID, title: String, document: CoreDocumentSubmission)
    case command(source: String, submission: CoreCommandSubmission? = nil)
}

struct CoreTaskActionInput {
    var fields: [String: String] = [:]
    var listScope: CoreTaskListScope = .tasks
    var target: OccurrenceRef?
    var snapshot: TaskAggregateSnapshot?
    var expectedDefinition: ObjectRevisionRef?
    var parent: ObjectRef?
    var documentSubmission: CoreDocumentSubmission?
    var commandSubmission: CoreCommandSubmission?
    var origin: CoreTaskDraftOrigin?
}

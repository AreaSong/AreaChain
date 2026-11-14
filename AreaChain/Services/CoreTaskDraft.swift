import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

/// 草稿属于事项会话，视图切换不会销毁输入或悄悄更新双 CAS 基线。
@MainActor @Observable
final class CoreTaskEditDraft {
    let id = UUID()
    private(set) var baseline: TaskAggregateSnapshot
    var title: String
    var body: String

    init(_ snapshot: TaskAggregateSnapshot) {
        baseline = snapshot; title = snapshot.definition.title
        body = Self.text(snapshot)
    }

    var isDirty: Bool {
        !title.utf8.elementsEqual(baseline.definition.title.utf8) || !body.utf8.elementsEqual(Self.text(baseline).utf8)
    }

    func rebase(after snapshot: TaskAggregateSnapshot) { baseline = snapshot }

    static func text(_ snapshot: TaskAggregateSnapshot) -> String {
        guard let block = snapshot.document.blocks.first, case .paragraph(let text) = block.content else { return "" }
        return text
    }
}

enum CoreTaskDraftOrigin {
    case composer(title: String, body: String)
    case editor(reference: OccurrenceRef, id: UUID, title: String, body: String)
    case command(source: String)
}

struct CoreTaskActionInput {
    var fields: [String: String] = [:]
    var target: OccurrenceRef?
    var snapshot: TaskAggregateSnapshot?
    var origin: CoreTaskDraftOrigin?
}

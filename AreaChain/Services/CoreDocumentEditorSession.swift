import CoreContracts
import Domain
import Foundation
import Observation

struct CoreDocumentSubmission: Equatable, Sendable {
    let id: UUID
    let editorID: UUID
    let baseline: ContentDocument
    let preview: ContentDocument
    let edits: [DocumentEdit]
    let context: DocumentEditContext
}

enum CoreDocumentEditorError: Error { case pendingSubmission, mismatchedSubmission, noHistory }

/// 任务和记录共用的结构化草稿；所有变更交既有Domain批规则校验，不重新生成块/表格身份。
@MainActor @Observable
final class CoreDocumentEditorSession {
    let id = UUID()
    private(set) var baseline: ContentDocument
    private(set) var document: ContentDocument { didSet { editGeneration = UUID() } }
    private(set) var editGeneration = UUID()
    private(set) var edits: [DocumentEdit] = []
    private(set) var pending: CoreDocumentSubmission? { didSet { editGeneration = UUID() } }
    private var previewRevision = ContentRevision.fresh()
    private var history: [[DocumentEdit]] = []
    private var future: [[DocumentEdit]] = []
    var location: BodyLocation.Position = .object

    init(_ document: ContentDocument) { baseline = document; self.document = document }

    var isDirty: Bool { document.blocks != baseline.blocks }
    var canUndo: Bool { history.last.map(allowsPendingPrefix) ?? false }
    var canRedo: Bool { future.last.map(allowsPendingPrefix) ?? false }

    func stage(_ edit: DocumentEdit) throws { try stage([edit]) }

    func stage(_ additions: [DocumentEdit]) throws {
        guard !additions.isEmpty else { return }
        var candidate = edits
        let protectedCount = pending?.edits.count ?? 0
        let coalesces = additions.count == 1 && candidate.count > protectedCount &&
            candidate.last.map { canCoalesce($0, additions[0]) } == true
        if coalesces { candidate[candidate.count - 1] = additions[0] }
        else { candidate += additions }
        let next = try preview(candidate, from: baseline, revision: previewRevision)
        if !coalesces { history.append(edits) }
        edits = candidate; document = next; future.removeAll()
    }

    func undoDraft() throws {
        guard let previous = history.last, allowsPendingPrefix(previous) else { throw CoreDocumentEditorError.noHistory }
        let next = try preview(previous, from: baseline, revision: previewRevision)
        history.removeLast(); future.append(edits); edits = previous; document = next
    }

    func redoDraft() throws {
        guard let following = future.last, allowsPendingPrefix(following) else { throw CoreDocumentEditorError.noHistory }
        let next = try preview(following, from: baseline, revision: previewRevision)
        future.removeLast(); history.append(edits); edits = following; document = next
    }

    func text(at position: BodyLocation.Position) throws -> String {
        try document.text(at: .init(owner: document.owner.object, position: position))
    }

    func prepareSubmission() throws -> CoreDocumentSubmission {
        guard pending == nil else { throw CoreDocumentEditorError.pendingSubmission }
        let value = CoreDocumentSubmission(id: UUID(), editorID: id, baseline: baseline, preview: document, edits: edits,
            context: .init(owner: baseline.owner, expectedRevision: baseline.revision, newRevision: .fresh()))
        pending = value
        return value
    }

    func rejected(_ submission: CoreDocumentSubmission) {
        guard pending?.id == submission.id else { return }
        pending = nil
    }

    /// 只去掉本请求已保存的前缀；等待回执期间的新编辑继续基于该回执结果，不读取并吞并远端新头。
    func acknowledge(_ submission: CoreDocumentSubmission, saved: ContentDocument) throws {
        guard submission.editorID == id, pending == submission, submission.baseline == baseline else {
            throw CoreDocumentEditorError.mismatchedSubmission
        }
        let expected = try submission.baseline.applying(submission.edits, context: submission.context).document
        guard saved == expected,
              Array(edits.prefix(submission.edits.count)) == submission.edits else {
            throw CoreDocumentEditorError.mismatchedSubmission
        }
        let remaining = Array(edits.dropFirst(submission.edits.count))
        let revision = ContentRevision.fresh()
        let next = try preview(remaining, from: saved, revision: revision)
        let retainedHistory = history.compactMap { suffix($0, after: submission.edits) }
        let retainedFuture = future.compactMap { suffix($0, after: submission.edits) }
        for state in retainedHistory + retainedFuture { _ = try preview(state, from: saved, revision: revision) }
        guard next.blocks == document.blocks else { throw CoreDocumentEditorError.mismatchedSubmission }
        baseline = saved; document = next; edits = remaining; previewRevision = revision
        pending = nil; history = retainedHistory; future = retainedFuture
    }

    private func preview(_ operations: [DocumentEdit], from source: ContentDocument,
                         revision: ContentRevision) throws -> ContentDocument {
        try source.applying(operations, context: .init(owner: source.owner,
            expectedRevision: source.revision, newRevision: revision)).document
    }

    private func allowsPendingPrefix(_ operations: [DocumentEdit]) -> Bool {
        guard let pending else { return true }
        return operations.count >= pending.edits.count && Array(operations.prefix(pending.edits.count)) == pending.edits
    }

    private func suffix(_ operations: [DocumentEdit], after prefix: [DocumentEdit]) -> [DocumentEdit]? {
        guard operations.count >= prefix.count, Array(operations.prefix(prefix.count)) == prefix else { return nil }
        return Array(operations.dropFirst(prefix.count))
    }

    private func canCoalesce(_ previous: DocumentEdit, _ next: DocumentEdit) -> Bool {
        switch (previous, next) {
        case (.replaceText(let left, _), .replaceText(let right, _)): return left == right
        case (.table(let left, .setCell(let row, let column, _)), .table(let right, .setCell(let otherRow, let otherColumn, _))):
            return left == right && row == otherRow && column == otherColumn
        default: return false
        }
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreRecordOrigin {
    case creator(id: UUID, title: String, day: String, document: CoreDocumentSubmission)
    case editor(reference: ObjectRef, id: UUID, title: String, day: String, document: CoreDocumentSubmission)
    case command(CoreCommandSubmission)
    case lifecycle(RecordAggregateSnapshot)
}

struct CoreRecordPending {
    let request: LocalRecordRequest
    let origin: CoreRecordOrigin
    let command: CoreCommandSubmission?
    let draftGeneration: CoreRecordDraftGeneration?

    func matches(_ output: RecordAggregateSnapshot) throws -> Bool {
        if case .setRecycled(let edit) = request.mutation, case .lifecycle(let prior) = origin {
            return edit.matches(output, replacing: prior)
        }
        guard !output.metadata.isRecycled else { return false }
        switch origin {
        case .creator(_, _, _, let submission), .editor(_, _, _, _, let submission):
            let expected = try submission.baseline.applying(submission.edits, context: submission.context).document
            return output.document == expected
        case .command: return true
        case .lifecycle: return false
        }
    }
}

enum CoreRecordCurrent {
    case active(RecordAggregateSnapshot), recycled, unavailable
}

enum CoreRecordMode: Equatable { case active, recycled }

extension CoreWorkspaceSession {
    @discardableResult func invokeRecord(_ operation: CoreRecordOperation, input: CoreRecordActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreRecordAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }
}

extension CoreRecordSession {
    @discardableResult func inspectRecycled(_ observed: RecordAggregateSnapshot) -> Bool {
        run {
            guard let present = self.onInspectRecycled,
                  try self.recycling.read(.reference(observed.metadata.reference.object)) == observed else {
                throw CoreRecordFailure.invalidInput
            }
            if self.recycling.mode != .recycled { try self.recycling.reload() }
            present(observed)
            self.messageKey = "records.recycled.preview"
        }
    }

    func reportConfirmed(_ submitted: CoreRecordPending, current: CoreRecordCurrent, archivedReceipt: Bool,
                         refreshed: Bool, object: ObjectRef) {
        let operation = submitted.request.mutation
        let feedback: String
        switch current {
        case .active:
            if operation.isLifecycle { onLifecycleRead?(object, true) }
            feedback = archivedReceipt ? "records.saved.active" : operation.feedback
        case .recycled:
            onLifecycleRead?(object, false)
            feedback = archivedReceipt ? operation.feedback : "records.saved.inactive"
        case .unavailable: feedback = "core.tasks.savedRefreshFailed"
        }
        messageKey = refreshed ? feedback : "core.tasks.savedRefreshFailed"
    }

    var hasUnsubmittedDrafts: Bool {
        !recycling.heldDrafts.isEmpty || creator.isDirty || drafts.values.contains(where: \.isDirty)
    }

    func isRetainedOrDirty(_ reference: ObjectRef) -> Bool {
        recycling.heldDrafts.contains(reference) || drafts[reference]?.isDirty == true ||
            (creatorHeldCandidate == reference && creator.isDirty)
    }

    func currentDraftGeneration(for origin: CoreRecordOrigin) -> CoreRecordDraftGeneration? {
        switch origin {
        case .creator(let id, _, _, _): return creator.id == id ? creator.generation : nil
        case .editor(let reference, let id, _, _, _):
            guard let draft = drafts[reference], draft.id == id else { return nil }
            return draft.generation
        case .command, .lifecycle: return nil
        }
    }

    func allowsHistoryChange(_ reference: ObjectRef) -> Bool {
        !isDirty(reference) && drafts[reference]?.document.pending == nil
    }

    func refreshAfterHistory(_ reference: ObjectRef) -> Bool {
        let refreshed = refresh()
        do { try refreshCleanDraft(reference); return refreshed }
        catch { return false }
    }

    func pendingBodySummary(_ object: ObjectRef) -> String? {
        guard let document = pendingCreationDocument(object) else { return nil }
        return Self.bodySummary(document)
    }

    static func bodySummary(_ document: ContentDocument) -> String? {
        let object = document.owner.object
        var parts: [String] = []
        for block in document.blocks {
            if case .table(let table) = block.content {
                parts += table.rows.flatMap { $0.cells.map(\.text) }
            } else if let text = try? document.text(at: .init(owner: object, position: .block(block.id))) {
                parts.append(text)
            }
        }
        let summary = parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " · ")
        return summary.isEmpty ? nil : String(summary.prefix(200))
    }

    var creatorHeldCandidate: ObjectRef { creator.document.baseline.owner.object }
    var isCreatorHeld: Bool { recycling.heldDrafts.contains(creatorHeldCandidate) }

    var writableDocuments: [CoreDocumentEditorSession] {
        let visible = drafts.filter { !recycling.heldDrafts.contains($0.key) }.values.map(\.document)
        return isCreatorHeld ? visible : [creator.document] + visible
    }

    func retainedDrafts(_ reference: ObjectRef) -> (document: CoreDocumentEditorSession, title: String, day: String,
                                                      generation: CoreRecordDraftGeneration)? {
        guard recycling.heldDrafts.contains(reference) else { return nil }
        if creatorHeldCandidate == reference { return (creator.document, creator.title, creator.dayText, creator.generation) }
        return drafts[reference].map { ($0.document, $0.title, $0.dayText, $0.generation) }
    }

    func qualify(_ value: RecordAggregateSnapshot) throws {
        try LibraryScope(library: library).validate(value.metadata.reference.object)
        guard value.metadata.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
    }

    func qualifyActive(_ value: RecordAggregateSnapshot) throws {
        try qualify(value)
        guard !value.metadata.isRecycled else { throw CoreRecordFailure.invalidInput }
    }

    static func displayTitle(_ value: RecordAggregateSnapshot) -> String {
        if let title = value.metadata.title { return title }
        for block in value.document.blocks {
            if let text = try? value.document.text(at: .init(owner: value.document.owner.object, position: .block(block.id))),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(text.prefix(100)) }
        }
        return CoreRecordDates.key(value.metadata.day)
    }
}

struct CoreRecordRetainedDraftTicket {
    let editor: UUID
    let generation: CoreRecordDraftGeneration
    let port: UUID

    @MainActor func matches(_ records: CoreRecordSession, target: ObjectRef?) -> Bool {
        guard port == records.documentPortGeneration, let target, let draft = records.retainedDrafts(target) else { return false }
        return editor == draft.document.id && generation == draft.generation
    }
}

extension RecordStatusEdit {
    func matches(_ output: RecordAggregateSnapshot, replacing prior: RecordAggregateSnapshot) -> Bool {
        let old = prior.metadata
        let expected = RecordMetadata(reference: .init(object: self.expected.object, revision: newRevision), title: old.title,
            day: old.day, createdAt: old.createdAt, modifiedAt: modifiedAt, protection: old.protection, isRecycled: recycled)
        return self.expected == old.reference && old.isRecycled != recycled && output.metadata == expected && output.document == prior.document
    }
}

extension LocalRecordMutation {
    var isLifecycle: Bool { if case .setRecycled = self { return true }; return false }

    var feedback: String {
        if case .setRecycled(let edit) = self { return edit.recycled ? "records.recycled.saved" : "records.restored.saved" }
        return "core.tasks.saved"
    }
}

@MainActor @Observable
final class CoreRecordRecycling {
    private var port: (any RecordRecyclingPort)?
    private let library: LibraryID
    private(set) var mode: CoreRecordMode = .active
    private(set) var generation = UUID()
    private(set) var items: [RecordAggregateSnapshot] = []
    private(set) var next: RecycledRecordCursor?
    private(set) var heldDrafts: Set<ObjectRef> = []

    init(port: any RecordPersistencePort, library: LibraryID) {
        self.port = port as? any RecordRecyclingPort
        self.library = library
    }

    private(set) var isRetired = false
    var isAvailable: Bool { port != nil && !isRetired }

    func replace(_ port: any RecordPersistencePort) {
        self.port = port as? any RecordRecyclingPort
        items = []; next = nil
        showActive()
    }

    func holdDraft(_ reference: ObjectRef) { heldDrafts.insert(reference) }
    func releaseDraft(_ reference: ObjectRef) { heldDrafts.remove(reference) }

    func showActive() { mode = .active; generation = UUID() }

    func retire() {
        isRetired = true
        port = nil
        items = []; next = nil
        showActive()
    }

    func read(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        guard let port else { throw CoreRecordFailure.invalidInput }
        let value = try port.readRecycledRecordTarget(lookup)
        try qualify(value)
        switch lookup {
        case .reference(let expected): guard value.metadata.reference.object == expected else { throw CoreRecordFailure.invalidInput }
        case .name(let name): guard value.metadata.title == name else { throw CoreRecordFailure.invalidInput }
        }
        return value
    }

    func reload() throws {
        guard let port else { throw CoreRecordFailure.invalidInput }
        let page = try port.listRecycledRecords(limit: 100, after: nil)
        try validate(page)
        items = page.items; next = page.next
        mode = .recycled; generation = UUID()
    }

    func more() throws {
        guard let port, mode == .recycled, let after = next else { return }
        let page = try port.listRecycledRecords(limit: 100, after: after)
        try validate(page)
        let seen = Set(items.map { $0.metadata.reference.object })
        guard !page.items.contains(where: { seen.contains($0.metadata.reference.object) }), page.next != after else {
            throw RecordDayQueryError.cursorMismatch
        }
        items += page.items; next = page.next
    }

    private func validate(_ page: RecycledRecordPage) throws {
        guard page.items.count <= 100, Set(page.items.map { $0.metadata.reference.object }).count == page.items.count else {
            throw RecordDayQueryError.cursorMismatch
        }
        try page.items.forEach(qualify)
    }

    private func qualify(_ value: RecordAggregateSnapshot) throws {
        try LibraryScope(library: library).validate(value.metadata.reference.object)
        guard value.metadata.isRecycled, value.metadata.protection == .ordinary else { throw CoreRecordFailure.invalidInput }
    }
}

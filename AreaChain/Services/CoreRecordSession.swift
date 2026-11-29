import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

private enum CoreRecordOrigin {
    case creator(id: UUID, title: String, day: String, document: CoreDocumentSubmission)
    case editor(reference: ObjectRef, id: UUID, title: String, day: String, document: CoreDocumentSubmission)
    case command(CoreCommandSubmission)
}

extension CoreRecordSession {
    func allowsHistoryChange(_ reference: ObjectRef) -> Bool {
        !isDirty(reference) && drafts[reference]?.document.pending == nil
    }

    func refreshAfterHistory(_ reference: ObjectRef) -> Bool {
        let refreshed = refresh()
        do { try refreshCleanDraft(reference); return refreshed }
        catch { return false }
    }
}

private struct CoreRecordPending {
    let request: LocalRecordRequest
    let origin: CoreRecordOrigin
    let command: CoreCommandSubmission?
}

enum CoreRecordFailure: Error { case invalidInput, unresolvedRequest, rejected, dirtyDraft, richBody }
enum CoreRecordListScope: String, CaseIterable { case records, references }

/// 记录元数据和正文只能通过真实Record聚合端口提交；不借旧DocumentPort绕过修改时刻/双基线。
@MainActor @Observable
final class CoreRecordSession {
    private var port: any RecordPersistencePort { didSet { documentPortGeneration = UUID() } }
    private(set) var documentPortGeneration = UUID()
    let library: LibraryID
    let commandBuffer: CoreCommandBuffer
    private let clock: () -> Date
    private let calendar: () -> Calendar
    private var pending: [ObjectRef: CoreRecordPending] = [:]
    private(set) var creator: CoreRecordCreateDraft
    private(set) var drafts: [ObjectRef: CoreRecordEditDraft] = [:]
    private(set) var editing: ObjectRef? { didSet { if editing != oldValue { editorSelectionGeneration = UUID() } } }
    private(set) var editorSelectionGeneration = UUID()
    private(set) var items: [RecordAggregateSnapshot] = []
    private(set) var next: RecordListCursor?
    private var dayList: (day: CivilDate, items: [RecordAggregateSnapshot], next: RecordDayListCursor?)?
    var listDay: CivilDate? { dayList?.day }
    var listItems: [RecordAggregateSnapshot] { dayList?.items ?? items }
    var listHasMore: Bool { dayList.map { $0.next != nil } ?? (next != nil) }
    private(set) var messageKey = "core.tasks.ready"
    var query = ""

    init(port: any RecordPersistencePort, library: LibraryID, commandBuffer: CoreCommandBuffer,
         clock: @escaping () -> Date = { .now }, calendar: @escaping () -> Calendar = { .current }) throws {
        self.port = port; self.library = library; self.commandBuffer = commandBuffer
        self.clock = clock; self.calendar = calendar
        creator = try CoreRecordCreateDraft(library: library)
    }

    func replacePort(_ port: any RecordPersistencePort) { self.port = port }

    var activeDraft: CoreRecordEditDraft? { editing.flatMap { drafts[$0] } }
    var pendingReferences: [ObjectRef] { pending.keys.sorted { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString } }
    func pendingMetadata(_ object: ObjectRef) -> RecordMetadata? {
        guard let mutation = pending[object]?.request.mutation else { return nil }
        switch mutation {
        case .create(let snapshot): return snapshot.metadata
        case .edit(let edit): return edit.metadata
        case .contentHistory: return nil
        }
    }
    func pendingBodySummary(_ object: ObjectRef) -> String? {
        guard case .create(let snapshot) = pending[object]?.request.mutation else { return nil }
        var parts: [String] = []
        for block in snapshot.document.blocks {
            if case .table(let table) = block.content {
                parts += table.rows.flatMap { $0.cells.map(\.text) }
            } else if let text = try? snapshot.document.text(at: .init(owner: object, position: .block(block.id))) {
                parts.append(text)
            }
        }
        let summary = parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " · ")
        return summary.isEmpty ? nil : String(summary.prefix(200))
    }
    var hasPendingRequests: Bool { !pending.isEmpty }
    func reportFailure(_ error: Error) -> Bool { run { throw error } }
    var visibleItems: [RecordAggregateSnapshot] {
        query.isEmpty ? listItems : listItems.filter { Self.displayTitle($0).localizedStandardContains(query) }
    }

    func isDirty(_ object: ObjectRef) -> Bool { drafts[object]?.isDirty == true || pending[object] != nil }
    func showCreator() { editing = nil }

    func readTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        let value = try port.readRecordTarget(lookup)
        try qualify(value)
        switch lookup {
        case .reference(let reference): guard value.metadata.reference.object == reference else { throw CoreRecordFailure.invalidInput }
        case .name(let title): guard value.metadata.title == title else { throw CoreRecordFailure.invalidInput }
        }
        return value
    }

    @discardableResult func open(_ reference: ObjectRef, expected: ObjectRevisionRef? = nil) -> Bool {
        run {
            let value = try self.readTarget(.reference(reference))
            guard expected.map({ $0 == value.metadata.reference }) ?? true else { throw CoreRecordFailure.invalidInput }
            if let pending = self.pending[reference], case .creator(let id, _, _, _) = pending.origin {
                guard self.creator.id == id else { throw CoreRecordFailure.invalidInput }
                // 创建待定仍只保留创建会话这一可编辑owner；读取本身不受阻。
                self.editing = nil
                self.messageKey = "core.tasks.uncertain"
                return
            }
            if let draft = self.drafts[reference] {
                if !draft.isDirty, draft.document.pending == nil, draft.baseline != value {
                    self.drafts[reference] = try CoreRecordEditDraft(value)
                }
            } else { self.drafts[reference] = try CoreRecordEditDraft(value) }
            self.editing = reference
            if self.drafts[reference]?.baseline != value { self.messageKey = "content.draft.remoteChanged" }
        }
    }

    @discardableResult func discard(_ reference: ObjectRef) -> Bool {
        run {
            guard self.pending[reference] == nil else { throw CoreRecordFailure.unresolvedRequest }
            self.drafts.removeValue(forKey: reference)
            if self.editing == reference { self.editing = nil }
            self.messageKey = "core.tasks.ready"
        }
    }

    @discardableResult func discardCreator() -> Bool {
        run {
            guard self.pending[self.creator.document.baseline.owner.object] == nil else { throw CoreRecordFailure.unresolvedRequest }
            self.creator = try CoreRecordCreateDraft(library: self.library)
        }
    }

    @discardableResult func saveCreator(protection: RecordProtection = .ordinary, command: CoreCommandSubmission? = nil) -> Bool {
        let draft = creator
        var submission: CoreDocumentSubmission?
        let result = run {
            guard protection == .ordinary else { throw RecordValidation.unsupportedProtection }
            guard self.pending[draft.document.baseline.owner.object] == nil else { throw CoreRecordFailure.unresolvedRequest }
            let captured = try draft.document.prepareSubmission(); submission = captured
            let mutation = try CoreRecordRequests.create(draft, submission: captured, at: self.clock(),
                calendar: self.calendar(), protection: protection)
            try self.submit(mutation, origin: .creator(id: draft.id, title: draft.title, day: draft.dayText, document: captured), command: command)
        }
        if !result, let submission, pending[draft.document.baseline.owner.object] == nil { draft.document.rejected(submission) }
        return result
    }

    @discardableResult func save(_ draft: CoreRecordEditDraft, command: CoreCommandSubmission? = nil) -> Bool {
        var submission: CoreDocumentSubmission?
        let object = draft.baseline.metadata.reference.object
        let result = run {
            guard self.pending[object] == nil else { throw CoreRecordFailure.unresolvedRequest }
            let captured = try draft.document.prepareSubmission(); submission = captured
            let mutation = try CoreRecordRequests.edit(draft, submission: captured, at: self.clock(), calendar: self.calendar())
            try self.submit(mutation, origin: .editor(reference: object, id: draft.id,
                title: draft.title, day: draft.dayText, document: captured), command: command)
        }
        if !result, let submission, pending[object] == nil { draft.document.rejected(submission) }
        return result
    }

    @discardableResult func commitCommand(_ mutation: LocalRecordMutation, source: String) -> Bool {
        run { try self.submit(mutation, origin: .command(self.commandBuffer.capture(source))) }
    }

    @discardableResult func createCommand(fields: [String: String], protection: RecordProtection, source: String) -> Bool {
        run {
            guard protection == .ordinary else { throw RecordValidation.unsupportedProtection }
            let draft = try CoreRecordCreateDraft(library: self.library)
            draft.title = fields["title"] ?? ""; draft.dayText = fields["date"] ?? ""
            if let body = fields["body"] { try draft.document.stage(CorePlainTextDocumentInput.edits(body, in: draft.document.document)) }
            let submission = try draft.document.prepareSubmission()
            try self.submit(CoreRecordRequests.create(draft, submission: submission, at: self.clock(), calendar: self.calendar()),
                origin: .command(self.commandBuffer.capture(source)))
        }
    }

    @discardableResult func editCommand(_ value: RecordAggregateSnapshot, fields: [String: String],
                                        protection: RecordProtection, source: String) -> Bool {
        run {
            guard protection == .ordinary else { throw RecordValidation.unsupportedProtection }
            guard !self.isDirty(value.metadata.reference.object) else { throw CoreContentFailure.dirtyDraft }
            let draft = try CoreRecordEditDraft(value)
            if let title = fields["title"] { draft.title = title }
            if let day = fields["date"] { draft.dayText = day }
            if let body = fields["body"] { try draft.document.stage(CorePlainTextDocumentInput.edits(body, in: value.document)) }
            let submission = try draft.document.prepareSubmission()
            try self.submit(CoreRecordRequests.edit(draft, submission: submission, at: self.clock(), calendar: self.calendar()),
                origin: .command(self.commandBuffer.capture(source)))
        }
    }

    @discardableResult func documentCommand(_ value: RecordAggregateSnapshot, operation: CoreDocumentOperation,
                                            command: CoreCommandSubmission) -> Bool {
        run {
            guard !self.isDirty(value.metadata.reference.object) else { throw CoreContentFailure.dirtyDraft }
            let draft = try CoreRecordEditDraft(value)
            try CoreDocumentOperations.apply(operation, to: draft.document)
            let submission = try draft.document.prepareSubmission()
            try self.submit(CoreRecordRequests.edit(draft, submission: submission, at: self.clock(), calendar: self.calendar()),
                origin: .command(command))
        }
    }

    @discardableResult func resolve(_ object: ObjectRef) -> Bool {
        run {
            guard let pending = self.pending[object] else { throw CoreRecordFailure.invalidInput }
            guard let result = try self.port.resolveRecord(pending.request.reference) else {
                self.messageKey = "core.tasks.notRecorded"; return
            }
            try self.accept(result, object: object, recovering: true)
        }
    }

    @discardableResult func retry(_ object: ObjectRef) -> Bool {
        run {
            guard let pending = self.pending[object] else { throw CoreRecordFailure.invalidInput }
            try self.accept(self.port.commitRecord(pending.request), object: object, recovering: true)
        }
    }

    @discardableResult func list(_ explicitDay: String?) -> Bool {
        run {
            if let explicitDay {
                try setDayList(CoreRecordDates.explicitDay(explicitDay, validation: .storedCivilDate))
            } else {
                try refreshAll()
                dayList = nil
            }
            messageKey = "core.tasks.ready"
        }
    }

    @discardableResult func refresh(scope: CoreRecordListScope = .records) -> Bool {
        run {
            if scope == .records, let day = listDay { try setDayList(day) }
            else { try refreshAll() }
            messageKey = "core.tasks.ready"
        }
    }

    @discardableResult func loadMore(scope: CoreRecordListScope = .records) -> Bool {
        run {
            if scope == .records, let current = dayList {
                guard let after = current.next else { return }
                let page = try readDayPage(current.day, after: after)
                let known = Set(current.items.map(\.metadata.reference.object))
                guard page.items.allSatisfy({ !known.contains($0.metadata.reference.object) }) else {
                    throw RecordDayQueryError.cursorMismatch
                }
                dayList = (current.day, current.items + page.items, page.next)
                messageKey = "core.tasks.ready"
                return
            }
            guard let cursor = self.next else { return }
            let page = try self.port.listRecords(limit: 100, after: cursor)
            try page.items.forEach(self.qualify)
            if let next = page.next { try LibraryScope(library: self.library).validate(next.object) }
            let known = Set(self.items.map { $0.metadata.reference.object })
            self.items += page.items.filter { !known.contains($0.metadata.reference.object) }
            self.next = page.next
            messageKey = "core.tasks.ready"
        }
    }

    private func refreshAll() throws {
        let page = try port.listRecords(limit: 100, after: nil)
        try page.items.forEach(qualify)
        if let next = page.next { try LibraryScope(library: library).validate(next.object) }
        items = page.items; next = page.next
    }

    private func setDayList(_ day: CivilDate) throws {
        let page = try readDayPage(day, after: nil)
        dayList = (day, page.items, page.next)
    }

    private func readDayPage(_ day: CivilDate, after: RecordDayListCursor?) throws -> RecordDayPage {
        let page = try port.listRecords(on: day, limit: 100, after: after)
        try page.items.forEach(qualify)
        guard page.items.allSatisfy({ $0.metadata.day == day }),
              Set(page.items.map(\.metadata.reference.object)).count == page.items.count,
              page.items.count <= 100 else { throw RecordDayQueryError.cursorMismatch }
        if let next = page.next {
            guard next.day == day, let last = page.items.last?.metadata, page.items.count == 100,
                  next.position == .init(createdAt: last.createdAt, object: last.reference.object) else {
                throw RecordDayQueryError.cursorMismatch
            }
        }
        return page
    }

    func prepareToClose() -> Bool {
        if !pending.isEmpty { messageKey = "core.tasks.uncertain"; return false }
        if creator.isDirty || drafts.values.contains(where: \.isDirty) { messageKey = "core.tasks.unsaved"; return false }
        return true
    }

    static func displayTitle(_ value: RecordAggregateSnapshot) -> String {
        if let title = value.metadata.title { return title }
        for block in value.document.blocks {
            if let text = try? value.document.text(at: .init(owner: value.document.owner.object, position: .block(block.id))),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(text.prefix(100)) }
        }
        return CoreRecordDates.key(value.metadata.day)
    }

    private func submit(_ mutation: LocalRecordMutation, origin: CoreRecordOrigin, command: CoreCommandSubmission? = nil) throws {
        let object: ObjectRef
        switch mutation {
        case .create(let value): object = value.metadata.reference.object
        case .edit(let value): object = value.reference
        case .contentHistory: throw CoreRecordFailure.invalidInput
        }
        try LibraryScope(library: library).validate(object)
        if case .command = origin, case .edit = mutation, isDirty(object) { throw CoreContentFailure.dirtyDraft }
        guard pending[object] == nil else { throw CoreRecordFailure.unresolvedRequest }
        let request = LocalRecordRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()), mutation: mutation)
        pending[object] = .init(request: request, origin: origin, command: command)
        try accept(port.commitRecord(request), object: object)
    }

    private func accept(_ outcome: CommitOutcome<RecordAggregateSnapshot>, object: ObjectRef, recovering: Bool = false) throws {
        guard let submitted = pending[object] else { throw CoreRecordFailure.invalidInput }
        let output: RecordAggregateSnapshot
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == submitted.request.reference else { throw CoreRecordFailure.invalidInput }
            output = receipt.output
        case .noChange(let receipt):
            guard receipt.request == submitted.request.reference else { throw CoreRecordFailure.invalidInput }
            output = receipt.output
        case .rejected:
            rejectDraft(submitted.origin); pending.removeValue(forKey: object)
            messageKey = "core.tasks.conflict"; throw CoreRecordFailure.rejected
        case .indeterminate(let reference):
            guard reference == submitted.request.reference else { throw CoreRecordFailure.invalidInput }
            throw CoreRecordFailure.unresolvedRequest
        }
        try qualify(output)
        guard output.metadata.reference.object == object else { throw CoreRecordFailure.invalidInput }
        try finishDraft(submitted.origin, saved: output, deferEditorRefresh: recovering)
        if let command = submitted.command { commandBuffer.acknowledge(command) }
        pending.removeValue(forKey: object)
        let refreshed = refresh()
        do {
            // 恢复先确认原草稿和输入；干净编辑器随后以当前正文为准。
            if recovering { try refreshCleanDraft(object) }
            messageKey = refreshed ? "core.tasks.saved" : "core.tasks.savedRefreshFailed"
        } catch { messageKey = "core.tasks.savedRefreshFailed" }
    }

    private func finishDraft(_ origin: CoreRecordOrigin, saved: RecordAggregateSnapshot, deferEditorRefresh: Bool) throws {
        switch origin {
        case .creator(let id, let title, let day, let document):
            guard creator.id == id else { return }
            let reference = saved.metadata.reference.object
            guard drafts[reference] == nil else { throw CoreRecordFailure.dirtyDraft }
            try creator.document.acknowledge(document, saved: saved.document)
            let draft = try CoreRecordEditDraft(saved, document: creator.document)
            draft.title = creator.title.utf8.elementsEqual(title.utf8) ? (saved.metadata.title ?? "") : creator.title
            draft.dayText = creator.dayText == day ? CoreRecordDates.key(saved.metadata.day) : creator.dayText
            drafts[reference] = draft
            if editing == nil { editing = reference }
            creator = try CoreRecordCreateDraft(library: library)
        case .editor(let reference, let id, let title, let day, let document):
            guard let draft = drafts[reference], draft.id == id else { return }
            try draft.acknowledge(saved, submission: document)
            if draft.title.utf8.elementsEqual(title.utf8) { draft.title = saved.metadata.title ?? "" }
            if draft.dayText == day { draft.dayText = CoreRecordDates.key(saved.metadata.day) }
        case .command(let source):
            if !deferEditorRefresh { try synchronizeCleanDraft(saved) }
            commandBuffer.acknowledge(source)
        }
    }

    private func refreshCleanDraft(_ reference: ObjectRef) throws {
        guard let draft = drafts[reference], !draft.isDirty, draft.document.pending == nil else { return }
        try synchronizeCleanDraft(readTarget(.reference(reference)))
    }

    func synchronizeCleanDraft(_ saved: RecordAggregateSnapshot) throws {
        let reference = saved.metadata.reference.object
        if let draft = drafts[reference], !draft.isDirty, draft.document.pending == nil, draft.baseline != saved {
            drafts[reference] = try CoreRecordEditDraft(saved)
        }
    }

    private func rejectDraft(_ origin: CoreRecordOrigin) {
        switch origin {
        case .creator(let id, _, _, let submission): if creator.id == id { creator.document.rejected(submission) }
        case .editor(let reference, let id, _, _, let submission):
            if let draft = drafts[reference], draft.id == id { draft.document.rejected(submission) }
        case .command: break
        }
    }

    private func qualify(_ value: RecordAggregateSnapshot) throws {
        try LibraryScope(library: library).validate(value.metadata.reference.object)
        guard value.metadata.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
    }

    private func run(_ action: () throws -> Void) -> Bool {
        do { try action(); return true }
        catch {
            switch error {
            case CoreRecordFailure.rejected: break
            case CoreRecordFailure.unresolvedRequest: messageKey = "core.tasks.uncertain"
            case CoreRecordFailure.dirtyDraft, CoreContentFailure.dirtyDraft: messageKey = "content.draft.commandBlocked"
            case CoreRecordFailure.richBody, CoreContentFailure.richBody: messageKey = "content.rich.required"
            case RecordValidation.unsupportedProtection: messageKey = "records.private.unsupported"
            case RecordValidation.emptyContent: messageKey = "records.empty"
            case DomainValidation.invalidDate: messageKey = "records.date.invalid"
            case RecordDayQueryError.staleCursor, RecordDayQueryError.cursorMismatch: messageKey = "records.list.refreshNeeded"
            default: messageKey = "core.tasks.failed"
            }
            return false
        }
    }
}

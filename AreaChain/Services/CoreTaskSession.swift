import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

/// 原生入口的唯一事项会话；仅在确定提交结果后刷新投影，不把异常当空列表。
@MainActor @Observable
final class CoreTaskSession {
    private var port: any TaskAggregatePersistencePort
    private var reconnect: (() throws -> any TaskAggregatePersistencePort)?
    let library: LibraryID
    private(set) var items: [TaskAggregateSnapshot] = []
    private(set) var next: OccurrenceRef?
    private(set) var pendingRequest: LocalTaskRequest?
    private var pendingOrigin: CoreTaskDraftOrigin?
    private(set) var editDrafts: [OccurrenceRef: CoreTaskEditDraft] = [:]
    private(set) var editing: OccurrenceRef?
    private(set) var messageKey = "core.tasks.ready"
    var createTitle = ""
    var createBody = ""
    var query = ""
    var commandDraft = ""
    let registry = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)

    init(port: any TaskAggregatePersistencePort, library: LibraryID,
         reconnect: (() throws -> any TaskAggregatePersistencePort)? = nil) {
        self.port = port; self.library = library; self.reconnect = reconnect
        registry.register(StandardActionCatalog.coreTaskActions(session: self))
    }

    var visibleItems: [TaskAggregateSnapshot] {
        guard !query.isEmpty else { return items }
        return items.filter { $0.definition.title.localizedStandardContains(query) }
    }

    var activeEditDraft: CoreTaskEditDraft? { editing.flatMap { editDrafts[$0] } }

    func installReconnect(_ reconnect: @escaping () throws -> any TaskAggregatePersistencePort) { self.reconnect = reconnect }

    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot {
        let snapshot = try port.readTarget(lookup)
        try LibraryScope(library: library).validate(snapshot.definition.reference.object)
        let matches: Bool
        switch lookup {
        case .occurrence(let reference): matches = snapshot.occurrence.reference == reference
        case .definition(let reference): matches = snapshot.definition.reference.object == reference
        case .name(let title): matches = snapshot.definition.title == title
        }
        guard matches else { throw CoreTaskFailure.invalidInput }
        return snapshot
    }

    func beginEditing(_ item: TaskAggregateSnapshot) {
        guard item.document.blocks.count <= 1,
              item.document.blocks.first.map({ if case .paragraph = $0.content { return true }; return false }) ?? true else {
            messageKey = "core.tasks.invalid"; return
        }
        let reference = item.occurrence.reference
        if editDrafts[reference] == nil { editDrafts[reference] = CoreTaskEditDraft(item) }
        editing = reference
    }

    func cancelEditing() {
        if case .editor(let reference, _, _, _) = pendingOrigin, reference == editing {
            messageKey = "core.tasks.uncertain"; return
        }
        if let editing { editDrafts.removeValue(forKey: editing) }
        editing = nil
    }

    @discardableResult func createFromDraft() -> Bool {
        invoke(.create, input: .init(fields: ["title": createTitle, "body": createBody],
            origin: .composer(title: createTitle, body: createBody)))
    }

    @discardableResult func save(_ draft: CoreTaskEditDraft) -> Bool {
        invoke(.edit, input: .init(fields: ["title": draft.title, "body": draft.body], target: draft.baseline.occurrence.reference,
            origin: .editor(reference: draft.baseline.occurrence.reference, id: draft.id, title: draft.title, body: draft.body)))
    }

    @discardableResult
    func invoke(_ operation: CoreTaskOperation, input: CoreTaskActionInput = .init()) -> Bool {
        do {
            guard let action = registry.action(for: ActionID(operation.rawValue)) as? CoreTaskAction else {
                throw CoreTaskFailure.invalidInput
            }
            try action.invoke(input)
            return true
        } catch {
            switch error {
            case CoreTaskFailure.rejected: break
            case CoreTaskFailure.unresolvedRequest: messageKey = "core.tasks.uncertain"
            case is CoreTaskFailure: messageKey = "core.tasks.invalid"
            default: messageKey = "core.tasks.failed"
            }
            return false
        }
    }

    @discardableResult
    func submitCommand() -> Bool {
        do {
            switch try CommandParser.parse(commandDraft) {
            case .search(let query): self.query = query; return true
            case .help: messageKey = "core.tasks.help"; return true
            case .command(let pipeline):
                let bound = try CommandBinder.bind(pipeline, registrations: CoreTaskOperation.allCases.map(\.registration))
                guard bound.steps.count == 1, let step = bound.steps.first,
                      let operation = CoreTaskOperation(rawValue: step.registration.contract.id) else {
                    throw CoreTaskFailure.invalidInput
                }
                var prepared = try input(for: step)
                prepared.origin = .command(source: commandDraft)
                return invoke(operation, input: prepared)
            }
        } catch { messageKey = "core.tasks.invalid"; return false }
    }

    func execute(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws {
        switch operation {
        case .refresh: try refresh()
        case .more: try loadMore()
        case .reconnect:
            guard let reconnect else { throw CoreTaskFailure.invalidInput }
            port = try reconnect(); try refresh()
        case .resolve: try resolve()
        case .retry:
            guard let request = pendingRequest else { throw CoreTaskFailure.invalidInput }
            try accept(port.commit(request))
        case .create, .edit, .complete, .reopen:
            guard pendingRequest == nil else { throw CoreTaskFailure.unresolvedRequest }
            var item = input.snapshot
            if let item, item.occurrence.reference != input.target { throw CoreTaskFailure.invalidInput }
            if case .editor(let reference, let id, _, _) = input.origin {
                guard let draft = editDrafts[reference], draft.id == id, reference == input.target else {
                    throw CoreTaskFailure.invalidInput
                }
                item = draft.baseline
            } else if item == nil, let reference = input.target {
                item = try readTarget(.occurrence(reference))
            }
            let mutation = try CoreTaskRequests.mutation(operation, fields: input.fields, item: item, library: library)
            let request = LocalTaskRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()), mutation: mutation)
            pendingRequest = request; pendingOrigin = input.origin
            try accept(port.commit(request))
        }
        if ![.create, .edit, .complete, .reopen].contains(operation) { finishCommand(input.origin) }
    }

    func refresh() throws {
        let page = try port.listTasks(limit: 100, after: nil)
        items = page.items; next = page.next
        messageKey = pendingRequest == nil ? "core.tasks.ready" : "core.tasks.uncertain"
    }

    func prepareToClose() -> Bool {
        guard pendingRequest == nil else { messageKey = "core.tasks.uncertain"; return false }
        let command = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard createTitle.isEmpty, createBody.isEmpty, !editDrafts.values.contains(where: \.isDirty),
              !command.hasPrefix("/") || command == "/" else {
            messageKey = "core.tasks.unsaved"; return false
        }
        return true
    }

    private func loadMore() throws {
        guard let next else { return }
        let page = try port.listTasks(limit: 100, after: next)
        let existing = Set(items.map { $0.occurrence.reference })
        items += page.items.filter { !existing.contains($0.occurrence.reference) }
        self.next = page.next
    }

    private func resolve() throws {
        guard let request = pendingRequest else { throw CoreTaskFailure.invalidInput }
        guard let result = try port.resolve(request.reference) else { messageKey = "core.tasks.notRecorded"; return }
        try accept(result)
    }

    private func accept(_ outcome: CommitOutcome<TaskAggregateSnapshot>) throws {
        let output: TaskAggregateSnapshot
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): output = receipt.output
        case .noChange(let receipt): output = receipt.output
        case .rejected:
            pendingRequest = nil; pendingOrigin = nil; messageKey = "core.tasks.conflict"
            throw CoreTaskFailure.rejected
        case .indeterminate:
            messageKey = "core.tasks.uncertain"; throw CoreTaskFailure.unresolvedRequest
        }
        finishDraft(after: output)
        pendingRequest = nil; pendingOrigin = nil
        // 刷新失败仍明确保留提交成功的事实，不把重试变成第二次业务操作。
        do { try refresh(); messageKey = "core.tasks.saved" }
        catch { messageKey = "core.tasks.savedRefreshFailed" }
    }

    private func finishDraft(after output: TaskAggregateSnapshot) {
        switch pendingOrigin {
        case .composer(let title, let body):
            if createTitle.utf8.elementsEqual(title.utf8), createBody.utf8.elementsEqual(body.utf8) {
                createTitle = ""; createBody = ""
            }
        case .editor(let reference, let id, let title, let body):
            guard let draft = editDrafts[reference], draft.id == id else { return }
            if draft.title.utf8.elementsEqual(title.utf8), draft.body.utf8.elementsEqual(body.utf8) {
                editDrafts.removeValue(forKey: reference)
                if editing == reference { editing = nil }
            } else { draft.rebase(after: output) }
        case .command: finishCommand(pendingOrigin)
        case nil: break
        }
    }

    private func finishCommand(_ origin: CoreTaskDraftOrigin?) {
        if case .command(let source) = origin, commandDraft.utf8.elementsEqual(source.utf8) { commandDraft = "" }
    }
}

enum CoreTaskFailure: Error { case invalidInput, unresolvedRequest, rejected }

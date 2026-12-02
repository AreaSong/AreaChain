import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreTaskCatalogSession {
    private(set) var items: [TaskMixedListItem] = []
    private(set) var query: TaskMixedListQuery?
    private(set) var next: TaskMixedListCursor?
    private(set) var evidence: TaskListFilterEvidence?
    private(set) var messageKey: String?
    private(set) var generation = UUID()
    var returnedFrom: CoreTaskCatalogReturn?
    var reveal: ObjectRef?
    @ObservationIgnored private var cancellation: ContentSearchCancellation?
    private var readingTab: UUID?
    private var job = UUID()

    func isReading(in workspace: CoreWorkspaceSession) -> Bool {
        readingTab == workspace.navigation.tabGeneration && workspace.tasks.planReads.contains(job)
    }

    func work(in workspace: CoreWorkspaceSession) -> Task<Void, Never>? { workspace.tasks.planReads.work(for: .tab(.allItems)) }

    func invalidate(in tasks: CoreTaskSession) {
        cancellation?.cancel(); cancellation = nil
        tasks.planReads.removePending(for: .tab(.allItems))
        job = UUID(); readingTab = nil
        items = []; query = nil; next = nil; evidence = nil; messageKey = nil; generation = UUID()
    }

    func suspend(from tab: UUID, in tasks: CoreTaskSession) {
        if readingTab == tab { invalidate(in: tasks) }
    }

    private struct Read {
        let job: UUID
        let source: CorePlanBrowseSource
        let query: TaskMixedListQuery
        let previous: TaskMixedListCursor?
        let command: CoreCommandSubmission?
    }

    func read(in workspace: CoreWorkspaceSession, extending: Bool = false, command: CoreCommandSubmission? = nil) throws {
        let tasks = workspace.tasks
        guard workspace.showsPlanLocation(.tab(.allItems)), tasks.usesTaskCatalog, tasks.documentEditingAvailable,
              let port = tasks.port as? any TaskMixedListPersistencePort else { throw CoreTaskFailure.invalidInput }
        let requested = TaskMixedListQuery(filter: tasks.taskFilters.value(for: .allItems))
        let after: TaskMixedListCursor?
        if extending {
            guard query == requested, let next, !isReading(in: workspace), messageKey == nil else { throw TaskPlanDayQueryError.staleCursor }
            after = next
        } else {
            invalidate(in: tasks)
            after = nil
        }
        let cancel = ContentSearchCancellation()
        cancellation = cancel; query = requested; job = UUID(); readingTab = workspace.navigation.tabGeneration
        let source = workspace.planBrowseSource(.tab(.allItems), generation: generation)
        let intent = Read(job: job, source: source, query: requested, previous: after, command: command)
        tasks.planReads.submit(location: .tab(.allItems), job: job, accepts: { [weak self, weak workspace] in
            guard let workspace else { return false }
            return self?.accepts(intent, in: workspace) == true
        }) { [weak self, weak workspace] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try port.listTaskCatalog(requested, limit: 100, after: after, cancellation: cancel) }
            }.value
            guard let workspace else { return }
            self?.publish(result, intent: intent, in: workspace)
        }
    }

    private func accepts(_ intent: Read, in workspace: CoreWorkspaceSession) -> Bool {
        let tasks = workspace.tasks
        return intent.job == job && workspace.showsPlanLocation(.tab(.allItems)) && tasks.usesTaskCatalog &&
            tasks.documentEditingAvailable && intent.source.tab == workspace.navigation.tabGeneration &&
            intent.source.port == tasks.documentPortGeneration && intent.query.filter == tasks.taskFilters.value(for: .allItems)
    }

    private func publish(_ result: Result<TaskMixedListPage, Error>, intent: Read, in workspace: CoreWorkspaceSession) {
        guard accepts(intent, in: workspace) else { return }
        do {
            let page = try result.get()
            try validate(page, intent: intent, library: workspace.library)
            items += page.items; next = page.next; evidence = page.evidence
            if let command = intent.command { workspace.tasks.commandBuffer.acknowledge(command) }
        } catch ContentSearchError.unavailableTag {
            messageKey = "core.task.filter.unavailable"
        } catch TaskPlanDayQueryError.staleCursor, TaskPlanDayQueryError.cursorMismatch {
            messageKey = "core.task.list.refreshNeeded"
        } catch {
            messageKey = "core.task.catalog.failed"
        }
    }

    private func validate(_ page: TaskMixedListPage, intent: Read, library: LibraryID) throws {
        var lower = intent.previous?.position.object.rawValue.uuidString
        guard page.items.count <= 100, page.evidence.filter == intent.query.filter, page.evidence.library == library,
              intent.previous == nil || evidence == page.evidence else { throw TaskPlanDayQueryError.cursorMismatch }
        for item in page.items {
            let position = item.object.object.rawValue.uuidString
            guard item.object.library == library, !item.definition.isRecycled, lower.map({ $0 < position }) != false,
                  Self.valid(item, filter: intent.query.filter) else { throw TaskPlanDayQueryError.cursorMismatch }
            lower = position
        }
        if let next = page.next {
            guard next.query == intent.query, next.position.library == library, next != intent.previous,
                  lower.map({ $0 <= next.position.object.rawValue.uuidString }) != false else {
                throw TaskPlanDayQueryError.cursorMismatch
            }
        }
    }

    private static func valid(_ item: TaskMixedListItem, filter: TaskListFilter) -> Bool {
        switch item {
        case .oneTime(let value): value.definition.kind == .oneTime && value.occurrence.reference.task == item.object &&
            filter.matchesReminders(!value.occurrence.timing.reminders.isEmpty)
        case .repeating(let value, _): filter.reminders == .all && value.definition.kind == .repeating && value.content.object == item.object
        }
    }
}

struct CoreTaskCatalogReturn {
    let id = UUID()
    let object: ObjectRef
    let filter: TaskListFilter
    let port: UUID
    let tab: UUID
    let editor: UUID
    let draft: UUID
}

extension CoreTaskSession {
    var taskCatalogAvailable: Bool { calendar.workspace != nil && definitions.isAvailable && port is any TaskMixedListPersistencePort }
    var usesTaskCatalog: Bool { taskCatalogAvailable && recurrence.range == nil && planDayQuery == nil && !recycling.showingRecycled }

    func readTaskCatalog(extending: Bool = false, command: CoreCommandSubmission? = nil) throws {
        guard let workspace = calendar.workspace else { throw CoreTaskFailure.invalidInput }
        if workspace.showsPlanLocation(.tab(.allItems)) {
            try taskCatalog.read(in: workspace, extending: extending, command: command)
        } else { taskCatalog.invalidate(in: self) }
    }
}

extension CoreWorkspaceSession {
    @discardableResult func refreshVisibleTaskCatalog() -> Bool {
        guard tasks.usesTaskCatalog, tasks.documentEditingAvailable, showsPlanLocation(.tab(.allItems)) else { return false }
        try? tasks.readTaskCatalog()
        return true
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreDashboardSource: Equatable {
    let generation: UUID
    let tab: UUID
    let taskPort: UUID
    let recordPort: UUID
    let tagPort: UUID?
}

struct CoreDashboardReturn {
    enum Detail {
        case task(editor: UUID, draft: UUID)
        case record(editor: UUID, draft: UUID)
        case resource(ObjectRef, presentation: UUID)
        case bookmark(ObjectRef, editor: UUID)
        case tag(ObjectRef, selection: UUID)
    }

    let id = UUID()
    let detail: Detail
    let tab: UUID
    let taskPort: UUID
    let recordPort: UUID
    let tagPort: UUID?
}

@MainActor @Observable
final class CoreDashboardSession {
    private(set) var port: (any DashboardReadingPort)?
    private(set) var zone: PlanningTimeZone?
    private(set) var snapshot: ApplicationCore.DashboardSnapshot?
    private(set) var drill: DashboardDrill?
    private(set) var rows: [DashboardRow] = []
    private(set) var next: DashboardDrillCursor?
    private(set) var messageKey: String?
    private(set) var isReading = false
    private(set) var generation = UUID()
    var returnedFrom: CoreDashboardReturn?

    private var wantedMetric: DashboardMetric?
    private var publishedTab: UUID?
    private var publishedTaskPort: UUID?
    private var publishedRecordPort: UUID?
    private var publishedTagPort: UUID?
    private var readingQuery: DashboardQuery?
    private var readingTab: UUID?
    @ObservationIgnored private var cancellation: ContentSearchCancellation?
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    func replace(_ port: (any DashboardReadingPort)?) {
        self.port = port
        returnedFrom = nil
        invalidate()
    }

    func invalidate() {
        stop()
        snapshot = nil
        publishedTab = nil
        publishedTaskPort = nil
        publishedRecordPort = nil
        publishedTagPort = nil
        drill = nil
        rows = []
        next = nil
        messageKey = nil
    }

    func suspend(from tab: UUID) {
        if readingTab == tab { stop() }
    }

    func selectZone(_ zone: PlanningTimeZone?) {
        if self.zone != zone {
            self.zone = zone
            wantedMetric = nil
            invalidate()
        }
    }

    func overview() {
        stop()
        wantedMetric = nil
        drill = nil
        rows = []
        next = nil
        messageKey = nil
    }

    func observe(_ workspace: CoreWorkspaceSession, force: Bool) {
        guard port != nil, workspace.dashboardIsVisible else { return }
        if let readingQuery, workspace.dashboardMatches(readingQuery), !force { return }
        if currentSnapshot(in: workspace) != nil, !force { return }
        guard force || messageKey == nil, let query = try? workspace.dashboardQuery() else {
            if messageKey == nil { messageKey = "core.dashboard.failed" }
            return
        }
        reload(query, workspace: workspace)
    }

    func choose(_ metric: DashboardMetric, workspace: CoreWorkspaceSession, command: CoreCommandSubmission?) throws {
        guard let snapshot = currentSnapshot(in: workspace) else { throw DashboardReadError.stale }
        let requested = try snapshot.drill(metric)
        if isReading { stop() }
        try read(requested, after: nil, workspace: workspace, command: command)
    }

    func more(workspace: CoreWorkspaceSession, command: CoreCommandSubmission?) throws {
        guard let drill, let next, try requireAnchor(in: workspace) == drill.anchor else { throw DashboardReadError.stale }
        try read(drill, after: next, workspace: workspace, command: command)
    }

    func requireAnchor(in workspace: CoreWorkspaceSession) throws -> DashboardReadAnchor {
        guard let snapshot = currentSnapshot(in: workspace), workspace.dashboardIsVisible, !isReading else {
            throw DashboardReadError.stale
        }
        return snapshot.anchor
    }

    func currentSnapshot(in workspace: CoreWorkspaceSession) -> ApplicationCore.DashboardSnapshot? {
        guard let snapshot, publishedTab == workspace.navigation.tabGeneration, publishedTaskPort == workspace.tasks.documentPortGeneration,
              publishedRecordPort == workspace.records.documentPortGeneration, publishedTagPort == workspace.tags?.portGeneration,
              workspace.dashboardMatches(snapshot.anchor.query) else { return nil }
        return snapshot
    }

    private func reload(_ query: DashboardQuery, workspace: CoreWorkspaceSession) {
        guard let port else { return }
        invalidate()
        readingQuery = query
        let cancel = begin(on: workspace)
        let source = workspace.dashboardSource
        work = Task { [weak self, weak workspace] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.scan(port, query: query, cancellation: cancel) }
            }.value
            guard let self, let workspace, self.accepts(source, query: query, in: workspace) else { return }
            self.completeWork()
            do {
                let value = try result.get()
                guard value.anchor.query == query else { throw DashboardReadError.queryMismatch }
                self.publishedTab = source.tab
                self.publishedTaskPort = source.taskPort
                self.publishedRecordPort = source.recordPort
                self.publishedTagPort = source.tagPort
                self.snapshot = value
                if let metric = self.wantedMetric {
                    if workspace.supportsDashboard(metric), (try? value.drill(metric)) != nil {
                        try self.choose(metric, workspace: workspace, command: nil)
                    } else {
                        self.overview()
                        self.messageKey = "core.dashboard.metricUnavailable"
                    }
                }
            } catch { self.report(error) }
        }
    }

    nonisolated private static func scan(_ port: any DashboardReadingPort, query: DashboardQuery,
                                        cancellation: ContentSearchCancellation) throws -> ApplicationCore.DashboardSnapshot {
        var cursor: DashboardScanCursor?
        while true {
            if cancellation.isCancelled { throw ContentSearchError.cancelled }
            switch try port.scanDashboard(query, after: cursor, cancellation: cancellation) {
            case .scanning(let next):
                guard next != cursor, next.anchor.query == query, cursor.map({ $0.anchor == next.anchor }) != false else {
                    throw DashboardReadError.queryMismatch
                }
                cursor = next
            case .complete(let value):
                guard value.anchor.query == query, cursor.map({ $0.anchor == value.anchor }) != false else {
                    throw DashboardReadError.queryMismatch
                }
                try port.checkDashboard(value.anchor, cancellation: cancellation)
                return value
            }
        }
    }

    private func read(_ requested: DashboardDrill, after: DashboardDrillCursor?, workspace: CoreWorkspaceSession,
                      command: CoreCommandSubmission?) throws {
        guard let port else { throw DashboardReadError.stale }
        let cancel = begin(on: workspace)
        let source = workspace.dashboardSource
        let query = requested.anchor.query
        readingQuery = query
        work = Task { [weak self, weak workspace] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try port.drillDashboard(requested, limit: 30, after: after, cancellation: cancel) }
            }.value
            guard let self, let workspace, self.accepts(source, query: query, in: workspace) else { return }
            self.completeWork()
            do {
                let page = try result.get()
                try self.publish(page, for: requested, extending: after != nil)
                if let command { workspace.tasks.commandBuffer.acknowledge(command) }
            } catch { self.report(error) }
        }
    }

    private func publish(_ page: DashboardDrillPage, for requested: DashboardDrill, extending: Bool) throws {
        let existing = extending ? rows : []
        let additions = page.rows.map(\.identity)
        guard page.drill == requested, page.next.map({ $0.drill == requested }) != false,
              page.rows.count <= 30, Set(additions).count == additions.count,
              additions.allSatisfy({ $0.library == requested.anchor.query.library }),
              Set(existing.map(\.identity)).isDisjoint(with: additions),
              !extending || page.next == nil || page.next != next else { throw DashboardReadError.queryMismatch }
        let total = existing.count + additions.count
        if let snapshot {
            let count = snapshot.count(requested.metric)
            guard total <= count, page.next != nil || total == count else { throw DashboardReadError.queryMismatch }
        }
        rows = existing + page.rows
        next = page.next
        drill = requested
        wantedMetric = requested.metric
        messageKey = nil
    }

    private func accepts(_ source: CoreDashboardSource, query: DashboardQuery, in workspace: CoreWorkspaceSession) -> Bool {
        guard generation == source.generation else { return false }
        guard workspace.dashboardSource == source, workspace.dashboardIsVisible, workspace.dashboardMatches(query) else {
            stop()
            if workspace.dashboardIsVisible { observe(workspace, force: true) }
            return false
        }
        return true
    }

    private func begin(on workspace: CoreWorkspaceSession) -> ContentSearchCancellation {
        let token = ContentSearchCancellation()
        cancellation = token
        readingTab = workspace.navigation.tabGeneration
        isReading = true
        messageKey = nil
        generation = UUID()
        return token
    }

    private func completeWork() {
        work = nil
        cancellation = nil
        readingQuery = nil
        readingTab = nil
        isReading = false
        generation = UUID()
    }

    private func stop() {
        cancellation?.cancel()
        work?.cancel()
        completeWork()
    }

    func report(_ error: Error) {
        if error is DashboardReadError {
            invalidate()
            messageKey = "core.dashboard.stale"
        } else {
            messageKey = "core.dashboard.failed"
        }
    }
}

enum CoreDashboardIdentity: Hashable {
    case execution(OccurrenceRef)
    case object(ObjectRef)

    var library: LibraryID {
        switch self {
        case .execution(let ref): ref.task.library
        case .object(let ref): ref.library
        }
    }

}

extension DashboardRow {
    var identity: CoreDashboardIdentity {
        switch self {
        case .execution(let value): .execution(value.reference)
        case .recent(let value): .object(value.revision.object)
        case .definition(let value): .object(value.definition.reference.object)
        case .tag(let value): .object(value.reference.object)
        }
    }

    var title: String? {
        switch self {
        case .execution(.recorded(let value)): value.definition.title
        case .execution(.derived(let value, _)): value.title
        case .recent(let value): value.title
        case .definition(let value): value.definition.title
        case .tag(let value): value.name
        }
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreTodayPreviews {
    let yesterday = CorePlanBrowseSession(location: .todayPreview(.yesterday))
    let upcoming = CoreTaskAttentionSession(location: .todayPreview(.upcoming))
    private(set) var expanded: Set<CoreTodayPreviewKind> = []
    var focused: CoreTodayPreviewKind?

    func attach(to workspace: CoreWorkspaceSession) {
        yesterday.workspace = workspace
        upcoming.workspace = workspace
    }

    func expand(_ kind: CoreTodayPreviewKind) { expanded.insert(kind) }

    func collapse(_ kind: CoreTodayPreviewKind) {
        expanded.remove(kind)
        if focused == kind { focused = nil }
        switch kind {
        case .yesterday: yesterday.clearOccurrence(); yesterday.invalidate()
        case .upcoming: upcoming.select(nil); upcoming.invalidate()
        }
    }

    func invalidate() {
        yesterday.invalidate()
        upcoming.invalidate()
    }

    func suspend(from tab: UUID) {
        yesterday.suspend(from: tab)
        upcoming.stopReading(from: tab)
    }

    func rows(in kind: CoreTodayPreviewKind) -> [TaskRecurrencePlanItem] {
        switch kind {
        case .yesterday: yesterday.rows
        case .upcoming: upcoming.currentEnvironment && upcoming.messageKey == nil ? upcoming.rows.map(\.item) : []
        }
    }

    func item(_ ref: OccurrenceRef, in kind: CoreTodayPreviewKind) -> TaskRecurrencePlanItem? {
        switch kind {
        case .yesterday: yesterday.item(ref)
        case .upcoming: upcoming.item(ref)
        }
    }

    func occurrence(in kind: CoreTodayPreviewKind) -> OccurrenceRef? {
        switch kind {
        case .yesterday: yesterday.occurrence
        case .upcoming: upcoming.occurrence
        }
    }

    func select(_ ref: OccurrenceRef?, in kind: CoreTodayPreviewKind) {
        switch kind {
        case .yesterday:
            if let ref { yesterday.selectOccurrence(ref) } else { yesterday.clearOccurrence() }
        case .upcoming: upcoming.select(ref)
        }
        if ref != nil { focused = kind }
        else if focused == kind { focused = nil }
    }
}

extension CoreWorkspaceSession {
    func showsPlanLocation(_ location: CorePlanReadLocation) -> Bool {
        navigation.selectedTab == location.tab && !hasPreview && search?.isPresented != true &&
            (location.preview.map { tasks.todayPreviews.expanded.contains($0) } ?? true)
    }

    func todayPreviewSource(_ kind: CoreTodayPreviewKind) -> CorePlanBrowseSource {
        let previews = tasks.todayPreviews
        switch kind {
        case .yesterday: return planBrowseSource(previews.yesterday)
        case .upcoming: return planBrowseSource(previews.upcoming.location, generation: previews.upcoming.generation)
        }
    }

    func observeTodayPreviews(force: Bool = false) {
        guard tasks.today.isCurrentPage, tasks.documentEditingAvailable else { return }
        if tasks.todayPreviews.expanded.contains(.yesterday) { observeYesterday(force: force) }
        if upcomingTodayAvailable, tasks.todayPreviews.expanded.contains(.upcoming) {
            observeAttention(tasks.todayPreviews.upcoming, scope: .init(lane: .upcoming), force: force)
        }
    }

    private func observeYesterday(force: Bool) {
        let yesterday = tasks.todayPreviews.yesterday
        do {
            let context = try tasks.today.previousDayContext()
            if context == yesterday.context, yesterday.hasCurrentRead { return }
            if !force, context == yesterday.context, yesterday.range != nil || yesterday.messageKey != nil { return }
            try yesterday.read(context, in: self, reload: force, confirmedRefresh: true)
        } catch { yesterday.reportInvalidRange() }
    }
}

extension CoreTaskSession {
    func selectedPlanReference(at location: CorePlanReadLocation) -> OccurrenceRef? {
        if location.tab == .today {
            guard todayPreviews.focused == location.preview else { return nil }
            return location.preview.map { todayPreviews.occurrence(in: $0) } ?? today.occurrence
        }
        if location.tab == .pending { return attention.occurrence }
        return activePlanBrowse?.occurrence
    }
}

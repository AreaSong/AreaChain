import Foundation
import Observation

enum CoreTodayPreviewKind: String, CaseIterable {
    case yesterday, upcoming
}

enum CorePlanReadLocation: Hashable {
    case tab(WorkspaceTab)
    case todayPreview(CoreTodayPreviewKind)

    var tab: WorkspaceTab {
        switch self {
        case .tab(let tab): tab
        case .todayPreview: .today
        }
    }

    var preview: CoreTodayPreviewKind? {
        if case .todayPreview(let kind) = self { return kind }
        return nil
    }
}

@MainActor @Observable final class CorePlanBrowseReadQueue {
    private struct Pending {
        let location: CorePlanReadLocation
        let job: UUID
        let accepts: () -> Bool
        let run: () async -> Void
    }
    private var active: Pending?
    private var pending: [Pending] = []
    private var work: Task<Void, Never>?

    func work(for location: CorePlanReadLocation) -> Task<Void, Never>? {
        active?.location == location || pending.contains { $0.location == location } ? work : nil
    }

    func contains(_ job: UUID) -> Bool { active?.job == job || pending.contains { $0.job == job } }

    func removePending(for location: CorePlanReadLocation) {
        pending.removeAll { $0.location == location }
    }

    func submit(location: CorePlanReadLocation, job: UUID, accepts: @escaping () -> Bool, run: @escaping () async -> Void) {
        // 切页只保留新页的读取，同页的不同区域仍分别等待并共用一个活动读取。
        pending.removeAll { $0.location.tab != location.tab || $0.location == location }
        pending.append(.init(location: location, job: job, accepts: accepts, run: run))
        if work == nil { work = Task { [weak self] in await self?.drain() } }
    }

    private func drain() async {
        defer { active = nil; work = nil }
        while !pending.isEmpty {
            let request = pending.removeFirst()
            guard request.accepts() else { continue }
            active = request
            await request.run()
            active = nil
        }
    }
}

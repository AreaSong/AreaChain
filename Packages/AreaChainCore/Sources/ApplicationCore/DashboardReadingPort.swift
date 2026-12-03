import CoreContracts
import Domain
import Foundation

public struct DashboardQuery: Equatable, Sendable {
    public let library: LibraryID
    public let zone: PlanningTimeZone
    public let observedAt: Instant
    public let today: CivilDate
    public let trendDays: [CivilDate]
    public let completionDays: [CivilDate]
    package let plan: OccurrencePlanRange
    package let dayPlans: [OccurrencePlanRange]
    private let completionRange: OccurrencePlanRange
    private let creationRange: OccurrencePlanRange
    private let zoneDataVersion: String

    public init(library: LibraryID, zone: PlanningTimeZone, observedAt: Instant) throws {
        let version = TimeZone.timeZoneDataVersion
        self.library = library
        self.zone = zone
        self.observedAt = observedAt
        let today = try RecurrenceWallClock.civilDay(of: observedAt, in: zone)
        self.today = today
        trendDays = try Self.days(ending: today, count: 7)
        completionDays = try Self.days(ending: today, count: 365)
        plan = try .init(dates: .init(start: trendDays[0], inclusiveEnd: today), zone: zone)
        dayPlans = try trendDays.map { try .init(dates: .singleDay($0), zone: zone) }
        completionRange = try .init(dates: .init(start: completionDays[0], inclusiveEnd: today), zone: zone)
        creationRange = try .init(dates: .init(start: completionDays[completionDays.count - 30], inclusiveEnd: today), zone: zone)
        zoneDataVersion = version
        try verifyZoneData()
    }

    public static func day(at instant: Instant, in zone: PlanningTimeZone) throws -> CivilDate {
        try RecurrenceWallClock.civilDay(of: instant, in: zone)
    }

    private static func days(ending end: CivilDate, count: Int) throws -> [CivilDate] {
        var days = [end]
        for _ in 1..<count { days.append(try days[days.count - 1].previousDay()) }
        return days.reversed()
    }

    package func verifyZoneData() throws {
        guard zoneDataVersion == TimeZone.timeZoneDataVersion else { throw DomainValidation.invalidTimeZone }
    }

    package func completionDay(_ time: Instant) throws -> CivilDate? {
        guard time <= observedAt, completionRange.instantSpans.contains(where: { $0.contains(time) }) else { return nil }
        return try Self.day(at: time, in: zone)
    }

    package func includesCreation(_ time: Instant) -> Bool {
        time <= observedAt && creationRange.instantSpans.contains { $0.contains(time) }
    }
}

public enum DashboardContentKind: String, CaseIterable, Hashable, Sendable {
    case record, resource, bookmark
}

public enum DashboardPlanScope: Hashable, Sendable {
    case trend, day(CivilDate), childrenToday
}

public enum DashboardPlanCategory: String, CaseIterable, Hashable, Sendable {
    case planned, processed, completed, skipped, cancelled, unresolved
}

public enum DashboardTagCategory: String, Hashable, Sendable {
    case all, completed
}

public enum DashboardDistributionMetric: Hashable, Sendable {
    case priority(TaskPriority?)
    case futurePlan
    case enabledRules
    case tag(ObjectRef, DashboardTagCategory)
    case matchingTags, activeTags
}

public enum DashboardMetric: Hashable, Sendable {
    case plan(DashboardPlanScope, DashboardPlanCategory)
    case completion(CivilDate?), unknownCompletion
    case recent(DashboardContentKind)
    case distribution(DashboardDistributionMetric)
}

public struct DashboardReadAnchor: Equatable, Sendable {
    public let query: DashboardQuery
    package let stamp: ListReadStamp

    package init(query: DashboardQuery, stamp: ListReadStamp) {
        self.query = query
        self.stamp = stamp
    }
}

public struct DashboardRecentContent: Equatable, Sendable {
    public let kind: DashboardContentKind
    public let revision: ObjectRevisionRef
    public let title: String?
    public let createdAt: Instant

    package init(kind: DashboardContentKind, revision: ObjectRevisionRef, title: String?, createdAt: Instant) {
        self.kind = kind; self.revision = revision; self.title = title; self.createdAt = createdAt
    }
}

public enum DashboardRow: Equatable, Sendable {
    case execution(TaskRecurrencePlanItem)
    case recent(DashboardRecentContent)
    case definition(TaskDefinitionPage.Candidate)
    case tag(LibraryTag)
}

public struct DashboardAttentionPreview: Equatable, Sendable {
    public let lane: TaskAttentionLane
    public let titles: [String]
    public let hasContinuation: Bool

    package init(lane: TaskAttentionLane, titles: [String], hasContinuation: Bool) {
        self.lane = lane; self.titles = titles; self.hasContinuation = hasContinuation
    }
}

public struct DashboardSnapshot: Equatable, Sendable {
    public let anchor: DashboardReadAnchor
    public let recent: [DashboardRecentContent]
    public let attention: [DashboardAttentionPreview]
    public let activeTags: [LibraryTag]
    package let counts: [DashboardMetric: Int]

    package init(anchor: DashboardReadAnchor, recent: [DashboardRecentContent], counts: [DashboardMetric: Int],
                 attention: [DashboardAttentionPreview], activeTags: [LibraryTag] = []) {
        self.anchor = anchor; self.recent = recent; self.counts = counts; self.attention = attention; self.activeTags = activeTags
    }

    public var matchingTags: [LibraryTag] {
        activeTags.filter { count(.distribution(.tag($0.reference.object, .all))) > 0 }
    }

    public func count(_ metric: DashboardMetric) -> Int {
        switch metric {
        case .distribution(.activeTags): activeTags.count
        case .distribution(.matchingTags): matchingTags.count
        default: counts[metric, default: 0]
        }
    }

    public func drill(_ metric: DashboardMetric) throws -> DashboardDrill {
        var directory: [LibraryTag]?
        switch metric {
        case .distribution(.activeTags): directory = activeTags
        case .distribution(.matchingTags): directory = matchingTags
        case .distribution(.tag(let tag, _)):
            guard activeTags.contains(where: { $0.reference.object == tag }) else { throw DashboardReadError.queryMismatch }
        case .plan(.day(let day), _):
            guard anchor.query.trendDays.contains(day) else { throw DashboardReadError.queryMismatch }
        case .completion(.some(let day)):
            guard anchor.query.completionDays.contains(day) else { throw DashboardReadError.queryMismatch }
        default: break
        }
        return .init(anchor: anchor, metric: metric, directory: directory)
    }
}

public struct DashboardDrill: Equatable, Sendable {
    public let anchor: DashboardReadAnchor
    public let metric: DashboardMetric

    package let directory: [LibraryTag]?

    package init(anchor: DashboardReadAnchor, metric: DashboardMetric, directory: [LibraryTag]?) {
        self.anchor = anchor; self.metric = metric; self.directory = directory
    }
}

package struct DashboardTagPosition: Equatable, Sendable {
    package let tag: String
    package let member: String
    package let occurrence: String?

    package init(tag: String, member: String, occurrence: String? = nil) {
        self.tag = tag; self.member = member; self.occurrence = occurrence
    }
}

package enum DashboardPosition: Equatable, Sendable {
    case plans(TaskPlanRangeCursor.Position)
    case physical(OccurrenceRef?)
    case rules(ObjectRef?)
    case tagCatalog(String?)
    case tagMembers(DashboardTagPosition?)
    case directory(Int)
    case recent(DashboardContentKind, String?)
    case attention(TaskAttentionLane)
}

public struct DashboardScanCursor: Equatable, Sendable {
    package let snapshot: DashboardSnapshot
    public var anchor: DashboardReadAnchor { snapshot.anchor }
    package let position: DashboardPosition

    package init(snapshot: DashboardSnapshot, position: DashboardPosition) {
        self.snapshot = snapshot; self.position = position
    }
}

public enum DashboardScan: Equatable, Sendable {
    case scanning(DashboardScanCursor)
    case complete(DashboardSnapshot)
}

public struct DashboardDrillCursor: Equatable, Sendable {
    public let drill: DashboardDrill
    package let position: DashboardPosition
    package let limit: Int

    package init(drill: DashboardDrill, position: DashboardPosition, limit: Int) {
        self.drill = drill; self.position = position; self.limit = limit
    }
}

public struct DashboardDrillPage: Equatable, Sendable {
    public let drill: DashboardDrill
    public let rows: [DashboardRow]
    public let next: DashboardDrillCursor?

    package init(drill: DashboardDrill, rows: [DashboardRow], next: DashboardDrillCursor?) {
        self.drill = drill; self.rows = rows; self.next = next
    }
}

public enum DashboardReadError: Error, Equatable, Sendable {
    case queryMismatch, stale
}

public protocol DashboardReadingPort: Sendable {
    func scanDashboard(_ query: DashboardQuery, after: DashboardScanCursor?,
                       cancellation: ContentSearchCancellation) throws -> DashboardScan
    func drillDashboard(_ drill: DashboardDrill, limit: Int, after: DashboardDrillCursor?,
                        cancellation: ContentSearchCancellation) throws -> DashboardDrillPage
    func checkDashboard(_ anchor: DashboardReadAnchor, cancellation: ContentSearchCancellation) throws
}

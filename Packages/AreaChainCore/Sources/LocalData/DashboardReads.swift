import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore: DashboardReadingPort {
    public func scanDashboard(_ query: DashboardQuery, after: DashboardScanCursor?,
                              cancellation: ContentSearchCancellation) throws -> DashboardScan {
        guard after?.snapshot.anchor.query == query || after == nil else { throw DashboardReadError.queryMismatch }
        return try dashboardRead(query, requiring: after?.snapshot.anchor, cancellation: cancellation) { db, anchor in
            try collectDashboard(anchor, from: after, in: db, cancellation: cancellation)
        }
    }

    public func drillDashboard(_ drill: DashboardDrill, limit: Int, after: DashboardDrillCursor?,
                               cancellation: ContentSearchCancellation) throws -> DashboardDrillPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after, after.drill != drill || after.limit != limit { throw DashboardReadError.queryMismatch }
        return try dashboardRead(drill.anchor.query, requiring: drill.anchor, cancellation: cancellation) { db, anchor in
            let reader = DashboardFacts(store: self, query: anchor.query, db: db, cancellation: cancellation)
            let position = after?.position ?? drill.initialPosition
            if case .directory(let offset) = position {
                return try drill.directoryPage(offset: offset, limit: limit, cancellation: cancellation)
            }
            let batch = try reader.read(position, limit: limit, metric: drill.metric)
            let rows = try batch.facts.compactMap { fact -> DashboardRow? in
                try cancellation.check()
                guard fact.metrics.contains(drill.metric) else { return nil }
                return try fact.row(store: self, db: db)
            }
            let next = batch.next.map { DashboardDrillCursor(drill: drill, position: $0, limit: limit) }
            return .init(drill: drill, rows: rows, next: next)
        }
    }

    public func checkDashboard(_ anchor: DashboardReadAnchor, cancellation: ContentSearchCancellation) throws {
        try dashboardRead(anchor.query, requiring: anchor, cancellation: cancellation) { _, _ in }
    }

    private func dashboardRead<T>(_ query: DashboardQuery, requiring expected: DashboardReadAnchor?,
                                  cancellation: ContentSearchCancellation,
                                  _ read: (Database, DashboardReadAnchor) throws -> T) throws -> T {
        guard query.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        try cancellation.check()
        try query.verifyZoneData()
        return try taskRecurrenceStore.queue.read { db in
            let anchor = DashboardReadAnchor(query: query, stamp: try listReadStamp(in: db))
            if let expected, expected != anchor { throw DashboardReadError.stale }
            try validateAggregateRead(db, cancellation: cancellation)
            let value = try read(db, anchor)
            try cancellation.check()
            try query.verifyZoneData()
            guard try listReadStamp(in: db) == anchor.stamp else { throw DashboardReadError.stale }
            return value
        }
    }

    private func collectDashboard(_ anchor: DashboardReadAnchor, from cursor: DashboardScanCursor?, in db: Database,
                                  cancellation: ContentSearchCancellation) throws -> DashboardScan {
        let position = cursor?.position ?? .plans(.recorded(after: nil))
        let reader = DashboardFacts(store: self, query: anchor.query, db: db, cancellation: cancellation)
        var attention = cursor?.snapshot.attention ?? []
        let batch: DashboardFacts.Batch
        if case .attention(let lane) = position {
            attention.append(try reader.attention(lane, stamp: anchor.stamp))
            batch = ([], nil)
        } else { batch = try reader.read(position, limit: 200) }
        var counts = cursor?.snapshot.counts ?? [:], recent = cursor?.snapshot.recent ?? []
        var tags = cursor?.snapshot.activeTags ?? []
        for fact in batch.facts {
            for metric in fact.metrics { counts[metric, default: 0] += 1 }
            if case .recent(let content) = fact.source { recent.append(content) }
            if case .tag(let tag) = fact.source { tags.append(tag) }
        }
        recent.sort { left, right in
            if left.createdAt != right.createdAt { return left.createdAt > right.createdAt }
            if left.kind != right.kind { return left.kind.rawValue < right.kind.rawValue }
            return left.revision.object.object.rawValue.uuidString < right.revision.object.object.rawValue.uuidString
        }
        let snapshot = DashboardSnapshot(anchor: anchor, recent: Array(recent.prefix(12)), counts: counts,
            attention: attention, activeTags: tags)
        guard let next = batch.next ?? position.nextPhase else { return .complete(snapshot) }
        return .scanning(.init(snapshot: snapshot, position: next))
    }
}

private extension DashboardDrill {
    var initialPosition: DashboardPosition {
        switch metric {
        case .plan: .plans(.recorded(after: nil))
        case .completion, .unknownCompletion, .distribution(.priority), .distribution(.futurePlan): .physical(nil)
        case .distribution(.enabledRules): .rules(nil)
        case .distribution(.tag): .tagMembers(nil)
        case .distribution(.activeTags), .distribution(.matchingTags): .directory(0)
        case .recent(let kind): .recent(kind, nil)
        }
    }

    func directoryPage(offset: Int, limit: Int, cancellation: ContentSearchCancellation) throws -> DashboardDrillPage {
        guard let directory, offset >= 0, offset <= directory.count else { throw DashboardReadError.queryMismatch }
        let end = min(offset + limit, directory.count)
        let rows = try directory[offset..<end].map { tag -> DashboardRow in
            try cancellation.check()
            return .tag(tag)
        }
        let next = end < directory.count ? DashboardDrillCursor(drill: self, position: .directory(end), limit: limit) : nil
        return .init(drill: self, rows: rows, next: next)
    }
}

private extension DashboardPosition {
    var nextPhase: Self? {
        switch self {
        case .plans: .physical(nil)
        case .physical: .rules(nil)
        case .rules: .tagCatalog(nil)
        case .tagCatalog: .tagMembers(nil)
        case .tagMembers: .recent(.record, nil)
        case .directory: nil
        case .recent(.record, _): .recent(.resource, nil)
        case .recent(.resource, _): .recent(.bookmark, nil)
        case .recent(.bookmark, _): .attention(.planPassed)
        case .attention(.planPassed): .attention(.deadlineOverdue)
        case .attention(.deadlineOverdue): .attention(.upcoming)
        case .attention(.upcoming): nil
        }
    }
}

struct DashboardFact {
    enum Source {
        case plan(TaskPlanCandidate, TaskDefinition)
        case execution(OccurrenceRef)
        case recent(DashboardRecentContent)
        case definition(TaskDefinitionPage.Candidate)
        case tag(LibraryTag)
    }

    let source: Source
    let metrics: [DashboardMetric]

    func row(store: TemporaryTaskStore, db: Database) throws -> DashboardRow {
        switch source {
        case .plan(let candidate, let definition):
            return .execution(try store.hydratePlanCandidate(candidate, definition: definition, in: db))
        case .execution(let reference):
            guard let snapshot = try store.aggregate(reference, in: db) else { throw TaskPersistenceError.corruptRecord }
            return .execution(.recorded(snapshot))
        case .recent(let value):
            return .recent(value)
        case .definition(let candidate):
            return .definition(candidate)
        case .tag(let tag):
            return .tag(tag)
        }
    }
}

private struct DashboardFacts {
    let store: TemporaryTaskStore
    let query: DashboardQuery
    let db: Database
    let cancellation: ContentSearchCancellation
    private var library: String { query.library.rawValue.uuidString }

    typealias Batch = (facts: [DashboardFact], next: DashboardPosition?)

    func read(_ position: DashboardPosition, limit: Int, metric: DashboardMetric? = nil) throws -> Batch {
        let distribution = DashboardDistributionRead(store: store, query: query, db: db, cancellation: cancellation)
        switch position {
        case .plans(let position): return try plans(position, limit: limit)
        case .physical(let after): return try physical(after, limit: limit)
        case .recent(let kind, let after): return try recent(kind, after: after, limit: limit)
        case .rules(let after): return try distribution.rules(after: after, limit: limit)
        case .tagCatalog(let after): return try distribution.tags(after: after, limit: limit)
        case .tagMembers(let after):
            let tag: ObjectRef?
            if case .distribution(.tag(let ref, _)) = metric { tag = ref } else { tag = nil }
            return try distribution.tagMembers(tag, after: after, limit: limit)
        case .attention, .directory: throw DashboardReadError.queryMismatch
        }
    }

    func attention(_ lane: TaskAttentionLane, stamp: ListReadStamp) throws -> DashboardAttentionPreview {
        let request = try TaskAttentionQuery(lane: lane, observedAt: query.observedAt, zone: query.zone)
        let band = try lane == .upcoming ? request.futureBand : request.currentPastBand
        let filter = TaskListFilter()
        let predicate = try TaskListReadPredicate(filter, in: db, scope: store.scope)
        let cursor = TaskAttentionCursor(query: request, stamp: stamp, limit: 3, band: band, filter: filter)
        var read = try TaskAttentionRead(cursor: cursor, store: store, predicate: predicate)
        let page = try read.page(in: db, cancellation: cancellation)
        let titles = page.rows.map { row in
            switch row.item {
            case .recorded(let snapshot): snapshot.definition.title
            case .derived(let definition, _): definition.title
            }
        }
        return .init(lane: lane, titles: titles, hasContinuation: page.next != nil)
    }

    private func plans(_ position: TaskPlanRangeCursor.Position, limit: Int) throws -> Batch {
        let predicate = try TaskListReadPredicate(.init(), in: db, scope: store.scope)
        var scan = TaskRecurrencePlanScan(query: query.plan, store: store, predicate: predicate, position: position)
        var facts: [DashboardFact] = []
        try scan.run(in: db, cancellation: cancellation, capacity: { limit - facts.count }) { candidate, definition in
            if let fact = try planFact(candidate, definition: definition) { facts.append(fact) }
        }
        return (facts, scan.position.map(DashboardPosition.plans))
    }

    private func planFact(_ candidate: TaskPlanCandidate, definition: TaskDefinition) throws -> DashboardFact? {
        let reference = candidate.key.reference
        let plan: OccurrencePlan, state: OccurrenceState
        switch candidate.source {
        case .recorded:
            guard let current = try store.occurrence(reference, in: db) else { throw TaskPersistenceError.corruptRecord }
            plan = current.timing.plan
            state = current.effectiveState.state
        case .derived(let target):
            plan = target.slot.plan
            state = .pending
        }
        let scopes = try planScopes(reference.task, plan: plan)
        guard !scopes.isEmpty else { return nil }
        let categories: [DashboardPlanCategory]
        if candidate.key.unresolved {
            categories = [.unresolved]
        } else {
            switch state {
            case .pending, .inProgress: categories = [.planned]
            case .completed: categories = [.planned, .processed, .completed]
            case .skipped: categories = [.planned, .processed, .skipped]
            case .cancelled: categories = [.planned, .processed, .cancelled]
            }
        }
        return .init(source: .plan(candidate, definition), metrics: scopes.flatMap { scope in categories.map { .plan(scope, $0) } })
    }

    private func planScopes(_ task: ObjectRef, plan: OccurrencePlan) throws -> [DashboardPlanScope] {
        if let parent = try parentID(task) {
            let today = query.dayPlans[query.dayPlans.count - 1]
            guard today.contains(plan) || today.includesUnresolved(plan) else { return [] }
            guard let definition = try store.definition(parent, in: db) else { throw TaskPersistenceError.corruptRecord }
            guard !definition.isRecycled, try parentID(parent) == nil else { return [] }
            return [.childrenToday]
        }
        return [.trend] + query.dayPlans.compactMap { range in
            range.contains(plan) || range.includesUnresolved(plan) ? .day(range.dates.start) : nil
        }
    }

    private func physical(_ after: OccurrenceRef?, limit: Int) throws -> Batch {
        var position = after, facts: [DashboardFact] = []
        for _ in 0..<512 where facts.count < limit {
            try cancellation.check()
            guard let occurrence = try store.nextPlanOccurrence(after: position, in: db) else { return (facts, nil) }
            position = occurrence.reference
            if let fact = try physicalFact(occurrence) { facts.append(fact) }
        }
        return (facts, .physical(position))
    }

    private func physicalFact(_ occurrence: TaskOccurrence) throws -> DashboardFact? {
        let effective = occurrence.effectiveState
        guard effective.completion != nil || effective.state == .pending || effective.state == .inProgress,
              let definition = try store.planDefinition(for: occurrence, in: db),
              try parentID(occurrence.reference.task) == nil else { return nil }
        var metrics: [DashboardMetric] = []
        if let time = effective.completion?.occurredAt {
            switch time {
            case .unknown: metrics = [.unknownCompletion]
            case .known(let instant):
                if let day = try query.completionDay(instant) { metrics = [.completion(nil), .completion(day)] }
            }
        } else if definition.kind == .oneTime {
            metrics = [.distribution(.priority(nil)), .distribution(.priority(definition.priority))]
            if try query.startsAfterToday(occurrence.timing.plan) { metrics.append(.distribution(.futurePlan)) }
        }
        guard !metrics.isEmpty else { return nil }
        return .init(source: .execution(occurrence.reference), metrics: metrics)
    }

    private func parentID(_ child: ObjectRef) throws -> ObjectRef? {
        guard let raw = try String.fetchOne(db, sql: "SELECT parent FROM task_parent_links WHERE library=? AND child=?",
            arguments: [library, child.object.rawValue.uuidString]) else { return nil }
        return try .init(library: query.library, object: .init(validating: raw))
    }

    private func recent(_ kind: DashboardContentKind, after: String?, limit: Int) throws -> Batch {
        let table: String = switch kind {
        case .record: "records"
        case .resource: "resources"
        case .bookmark: "bookmarks"
        }
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM \(table) WHERE library=? AND recycled=0 AND object>? ORDER BY object LIMIT 512",
            arguments: [library, after ?? ""])
        var last = after, facts: [DashboardFact] = []
        for _ in 0..<512 where facts.count < limit {
            try cancellation.check()
            guard let row = try rows.next() else { return (facts, nil) }
            last = row["object"]
            guard let content = try recentContent(kind, row: row), query.includesCreation(content.createdAt) else { continue }
            facts.append(.init(source: .recent(content), metrics: [.recent(kind)]))
        }
        return (facts, .recent(kind, last))
    }

    private func recentContent(_ kind: DashboardContentKind, row: Row) throws -> DashboardRecentContent? {
        switch kind {
        case .record:
            let value = try RecordStoreValidation.metadata(row, scope: store.scope)
            guard value.protection == .ordinary else { return nil }
            return .init(kind: kind, revision: value.reference, title: value.title, createdAt: value.createdAt)
        case .resource:
            let value = try ResourceStoreValidation.metadata(row, scope: store.scope)
            guard value.protection == .ordinary else { return nil }
            return .init(kind: kind, revision: value.reference, title: value.name, createdAt: value.createdAt)
        case .bookmark:
            let value = try BookmarkStoreRows.snapshot(row, scope: store.scope)
            return .init(kind: kind, revision: value.reference, title: value.displayTitle, createdAt: value.createdAt)
        }
    }
}

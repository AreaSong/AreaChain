import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension DashboardQuery {
    func startsAfterToday(_ plan: OccurrencePlan) throws -> Bool {
        switch plan {
        case .unscheduled, .unresolved: false
        case .allDay(let range): range.start > today
        case .point(let point): try RecurrenceWallClock.isAfter(today, at: point.instant, in: zone)
        case .interval(let interval): try RecurrenceWallClock.isAfter(today, at: interval.start, in: zone)
        }
    }
}

struct DashboardDistributionRead {
    let store: TemporaryTaskStore
    let query: DashboardQuery
    let db: Database
    let cancellation: ContentSearchCancellation
    private var library: String { query.library.rawValue.uuidString }
    typealias Batch = (facts: [DashboardFact], next: DashboardPosition?)

    func rules(after: ObjectRef?, limit: Int) throws -> Batch {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT t.library,t.object,t.revision,t.payload,t.recycled,d.revision AS content_revision
            FROM task_recurrence_rules r JOIN tasks t ON t.library=r.library AND t.object=r.task
            JOIN documents d ON d.library=t.library AND d.object=t.object AND d.kind='taskDescription'
            WHERE r.library=? AND r.task>? AND r.ordinal=0 AND t.recycled=0
              AND NOT EXISTS (SELECT 1 FROM task_parent_links p WHERE p.library=t.library AND p.child=t.object)
            ORDER BY r.task LIMIT 512
            """, arguments: [library, after?.object.rawValue.uuidString ?? ""])
        var last = after, facts: [DashboardFact] = []
        for _ in 0..<512 where facts.count < limit {
            try cancellation.check()
            guard let row = try rows.next() else { return (facts, nil) }
            let candidate = try store.taskDefinitionCandidate(row)
            let object = candidate.definition.reference.object
            last = object
            guard candidate.definition.kind == .repeating,
                  let head = try TaskRecurrenceRows.head(object, in: db, scope: store.scope) else {
                throw TaskPersistenceError.corruptRecord
            }
            if head.availability == .active {
                facts.append(.init(source: .definition(candidate), metrics: [.distribution(.enabledRules)]))
            }
        }
        return (facts, .rules(last))
    }

    func tags(after: String?, limit: Int) throws -> Batch {
        let rows = try Row.fetchAll(db, sql: """
            SELECT * FROM tags WHERE library=? AND recycled=0 AND object>? ORDER BY object LIMIT ?
            """, arguments: [library, after ?? "", limit + 1])
        let facts = try rows.prefix(limit).map { row -> DashboardFact in
            try cancellation.check()
            return .init(source: .tag(try TagRows.tag(row, scope: store.scope)), metrics: [])
        }
        let next = rows.count > limit ? DashboardPosition.tagCatalog(rows[limit - 1]["object"]) : nil
        return (facts, next)
    }

    /// 先按关系主键取有界原候选，再检查资格，扫过一页无匹配也会推进。
    static func membersSQL(restrictTag: Bool, continuingMember: Bool) -> String {
        let comparison = continuingMember ? ">=" : ">"
        let seek = restrictTag ? "tag=? AND member\(comparison)?" : "(tag,member)\(comparison)(?,?)"
        return """
            WITH candidates AS MATERIALIZED (
                SELECT * FROM tag_memberships WHERE library=? AND \(seek) ORDER BY tag,member LIMIT ?
            )
            SELECT m.tag,m.member,(
                m.linked=1 AND m.member_kind='task' AND g.recycled=0 AND t.recycled=0
                AND NOT EXISTS (SELECT 1 FROM task_parent_links p WHERE p.library=m.library AND p.child=m.member)
                AND NOT EXISTS (SELECT 1 FROM task_recurrence_rules r WHERE r.library=m.library AND r.task=m.member AND r.ordinal=0)
            ) AS eligible
            FROM candidates m
            LEFT JOIN tags g ON g.library=m.library AND g.object=m.tag
            LEFT JOIN tasks t ON t.library=m.library AND t.object=m.member
            ORDER BY m.tag,m.member
            """
    }

    static let occurrencesSQL = """
        SELECT task,occurrence,revision,payload FROM occurrences
        WHERE library=? AND task=? AND occurrence>? ORDER BY occurrence LIMIT ?
        """

    func tagMembers(_ tag: ObjectRef?, after: DashboardTagPosition?, limit: Int) throws -> Batch {
        if let tag { try TagRows.requireActive(tag, in: db, scope: store.scope) }
        let budget = min(512, 2 * limit)
        let arguments: StatementArguments = [library, tag?.object.rawValue.uuidString ?? after?.tag ?? "", after?.member ?? "", budget]
        let sql = Self.membersSQL(restrictTag: tag != nil, continuingMember: after?.occurrence != nil)
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        var facts: [DashboardFact] = [], last = after
        for _ in 0..<budget {
            try cancellation.check()
            guard facts.count < limit else { break }
            guard let row = try rows.next() else { return (facts, nil) }
            let edge = DashboardTagPosition(tag: row["tag"], member: row["member"])
            let resume = edge.tag == after?.tag && edge.member == after?.member ? after?.occurrence : nil
            last = edge
            guard row["eligible"] as Bool? == true else { continue }
            let page = try tagExecutions(edge, after: resume, limit: limit - facts.count)
            facts += page.facts
            if let next = page.next { return (facts, .tagMembers(next)) }
        }
        return (facts, .tagMembers(last))
    }

    private func tagExecutions(_ edge: DashboardTagPosition, after: String?, limit: Int) throws
        -> (facts: [DashboardFact], next: DashboardTagPosition?) {
        let tag = try ObjectRef(library: query.library, object: .init(validating: edge.tag))
        let rows = try Row.fetchAll(db, sql: Self.occurrencesSQL, arguments: [library, edge.member, after ?? "", limit + 1])
        let facts = try rows.prefix(limit).map { row -> DashboardFact in
            try cancellation.check()
            let ref = try store.occurrenceReference(row)
            let occurrence = try TaskStoreRowValidation.occurrence(row, reference: ref)
            var metrics: [DashboardMetric] = [.distribution(.tag(tag, .all))]
            if occurrence.effectiveState.state == .completed { metrics.append(.distribution(.tag(tag, .completed))) }
            return .init(source: .execution(ref), metrics: metrics)
        }
        guard rows.count > limit else { return (facts, nil) }
        return (facts, .init(tag: edge.tag, member: edge.member, occurrence: rows[limit - 1]["occurrence"]))
    }
}

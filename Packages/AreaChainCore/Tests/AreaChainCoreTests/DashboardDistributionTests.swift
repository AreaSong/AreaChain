import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class DashboardDistributionTests: XCTestCase {
    private var library: LibraryID { DomainExamples.scope.library }

    func testAllDomainPrioritiesAndFutureStartsUseOnlyOpenTopLevelOneTimeExecutions() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let unscheduled = try seed(1, priority: .importantAndUrgent, store)
        let deadline = try seed(2, timing: .init(deadline: .instant(instant("2026-03-09T23:00:00Z"))), priority: .important, store)
        let future = try seed(3, timing: .init(plan: .allDay(.singleDay(day(30)))), priority: .urgent, store)
        let interval = try PlannedInterval(start: instant("2026-03-08T22:00:00Z"), endExclusive: instant("2026-03-11T22:00:00Z"),
            timeZone: .init("UTC"))
        let overnight = try seed(4, timing: .init(plan: .interval(interval)), priority: .unmarked, store)
        let point = try seed(5, timing: .init(plan: .point(.init(instant: instant("2026-03-09T00:10:00Z"), timeZone: .init("UTC")))),
            priority: .unmarked, store)
        let futurePlan = try OccurrencePlan.allDay(.singleDay(day(30)))
        for (index, command) in [(6, OccurrenceCommand.complete), (7, .skip), (8, .cancel)] {
            _ = try change(seed(index, timing: .init(plan: futurePlan), store), command, store)
        }
        _ = try change(deadline, .start, store)
        let root = try seed(9, store), child = try seed(10, timing: .init(plan: futurePlan), store), grand = try seed(11, store)
        try attach(child, to: root, store)
        try attach(grand, to: child, store)
        try recycle(root, store)
        let query = try query(at: "2026-03-08T20:00:00Z")
        let value = try collect(query, store)
        let bins: [(TaskPriority, Set<OccurrenceRef>)] = [
            (.importantAndUrgent, [unscheduled.occurrence.reference]), (.important, [deadline.occurrence.reference]),
            (.urgent, [future.occurrence.reference]), (.unmarked, [overnight.occurrence.reference, point.occurrence.reference])
        ]
        for (priority, expected) in bins {
            XCTAssertEqual(Set(try refs(.priority(priority), value, store)), expected)
        }
        XCTAssertEqual(value.count(.distribution(.priority(nil))), 5)
        XCTAssertEqual(Set(try refs(.futurePlan, value, store)), [future.occurrence.reference, point.occurrence.reference])
        let pacific = try collect(self.query(at: "2026-03-08T20:00:00Z", zone: "America/Los_Angeles"), store)
        XCTAssertEqual(try refs(.futurePlan, pacific, store), [future.occurrence.reference])
    }

    func testFutureCivilDayAcrossRollbackAndExtremelyDistantStarts() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let zone = try PlanningTimeZone("America/St_Johns")
        let future = try seed(1, timing: .init(plan: .point(.init(
            instant: instant("1988-10-30T01:30:20Z"), timeZone: zone))), store)
        _ = try seed(2, timing: .init(plan: .point(.init(instant: instant("1988-10-30T01:35:00Z"), timeZone: zone))), store)
        let extreme = try seed(3, timing: .init(plan: .point(.init(
            instant: DomainExamples.instant(1e13), timeZone: zone))), store)
        _ = try seed(4, timing: .init(plan: .point(.init(instant: DomainExamples.instant(-1e13), timeZone: zone))), store)
        let value = try collect(query(at: "1988-10-30T01:29:00Z", zone: zone.identifier), store)
        XCTAssertEqual(value.anchor.query.today.day, 29)
        XCTAssertEqual(Set(try refs(.futurePlan, value, store)), [future.occurrence.reference, extreme.occurrence.reference])
        XCTAssertEqual(value.count(.distribution(.priority(nil))), 4)
    }

    func testEnabledRuleHeadsIncludeZeroExecutionsAndConfigurationPastItsLastSlot() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let zero = try repeating(1, anchor: day(20), end: nil, action: nil, store)
        let exhausted = try repeating(2, anchor: day(1), end: day(2), action: nil, store)
        _ = try repeating(3, anchor: day(10), end: nil, action: .pause, store)
        _ = try repeating(4, anchor: day(10), end: nil, action: .end, store)
        let value = try collect(query(at: "2026-03-08T20:00:00Z"), store)
        let definitions = try drill(.enabledRules, value, store, limit: 1).compactMap {
            if case .definition(let candidate) = $0 { candidate.definition.reference.object } else { nil }
        }
        XCTAssertEqual(Set(definitions), [zero, exhausted])
        XCTAssertEqual(value.count(.distribution(.priority(nil))), 0)
        XCTAssertEqual(value.count(.distribution(.futurePlan)), 0)
        XCTAssertTrue(try store.listTasks(limit: 10).items.isEmpty)

        let head = try store.readRecurringTask(.definition(exhausted))
        let end = try TaskRecurrenceChange(reference: identity(), task: exhausted, expected: head.commit,
            boundary: .init(track: head.rule.track, coordinate: .civil(day(1))), edit: .end)
        guard case .committed = try store.changeRecurringTask(end) else { return XCTFail("预期明确结束已耗尽的规则") }
        let containingTwo = try collect(query(at: "2026-03-21T20:00:00Z"), store)
        let trend = DashboardMetric.plan(.trend, .planned)
        let page = try store.drillDashboard(containingTwo.drill(trend), limit: 10, after: nil, cancellation: .init())
        let opportunities = page.rows.compactMap {
            if case .execution(.derived(_, let selection)) = $0 { selection.reference } else { nil }
        }
        XCTAssertEqual(containingTwo.count(trend), 2)
        XCTAssertEqual(Set(opportunities).count, 2)
        XCTAssertTrue(opportunities.allSatisfy { $0.task == zero })
        XCTAssertNil(page.next)
        XCTAssertEqual(containingTwo.count(.distribution(.enabledRules)), 1)
        for opportunity in opportunities { XCTAssertNil(try store.readTask(opportunity)) }
    }

    func testDirectTagsOverlapButNeverInheritAndOldAnchorFailsAfterTagLifecycleABA() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), external = try fixture.open()
        defer { try? store.close(); try? external.close() }
        let root = try seed(1, store), child = try seed(2, store)
        let skipped = try change(seed(3, store), .skip, store), cancelled = try change(seed(4, store), .cancel, store)
        _ = try seed(5, store)
        let alpha = try tag(10, "Alpha", store), beta = try tag(11, "Beta", store), empty = try tag(12, "Empty", store)
        _ = try change(root, .complete, store)
        try attach(child, to: root, store)
        for (tag, task) in [(alpha, root), (beta, root), (alpha, child), (alpha, skipped), (beta, cancelled)] {
            try link(tag, task.definition.reference.object, kind: .task, store)
        }
        let query = try query(at: "2026-03-08T20:00:00Z")
        let original = try collect(query, store)
        let alphaMetric = DashboardDistributionMetric.tag(alpha.reference.object, .all)
        let betaMetric = DashboardDistributionMetric.tag(beta.reference.object, .all)
        XCTAssertEqual(try refs(alphaMetric, original, store), [root.occurrence.reference, skipped.occurrence.reference])
        XCTAssertEqual(try refs(betaMetric, original, store), [root.occurrence.reference, cancelled.occurrence.reference])
        XCTAssertEqual(try refs(.tag(beta.reference.object, .completed), original, store), [root.occurrence.reference])
        XCTAssertEqual(original.count(.distribution(.matchingTags)), 2)
        XCTAssertEqual(original.count(.distribution(.activeTags)), 3)
        XCTAssertEqual(try drill(.activeTags, original, store, limit: 1), [.tag(alpha), .tag(beta), .tag(empty)])
        XCTAssertTrue(try drill(.tag(empty.reference.object, .all), original, store, limit: 1).isEmpty)
        let recycled = try lifecycle(alpha, recycled: true, external)
        let hidden = try collect(query, store)
        XCTAssertEqual(hidden.matchingTags, [beta])
        XCTAssertThrowsError(try hidden.drill(.distribution(alphaMetric)))
        let restored = try lifecycle(recycled, recycled: false, external)
        XCTAssertThrowsError(try refs(alphaMetric, original, store)) { XCTAssertEqual($0 as? DashboardReadError, .stale) }
        let current = try collect(query, store)
        XCTAssertEqual(current.matchingTags, [restored, beta])
        XCTAssertEqual(try refs(alphaMetric, current, store).count, 2)
    }

    func testTagSeekIsIndexedAndSparsePagesContinueAcrossManyExecutionsOfOneMember() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let scopeTag = try tag(100, "Scope", store)
        let recycled = try tag(101, "Unrelated", store)
        let child = try seed(1, store), parent = try seed(2, store), target = try seed(99, store)
        try attach(child, to: parent, store)
        try link(scopeTag, child.definition.reference.object, kind: .task, store)
        try link(scopeTag, parent.definition.reference.object, kind: .task, store)
        try recycle(parent, store)
        try link(recycled, target.definition.reference.object, kind: .task, store)
        _ = try lifecycle(recycled, recycled: true, store)
        try link(scopeTag, target.definition.reference.object, kind: .task, store)
        let expected = try addExecutions(count: 202, to: target, using: fixture)
        let record = try RecordPersistenceExamples.snapshot(1)
        _ = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.create(record))))
        try link(scopeTag, record.metadata.reference.object, kind: .record, store)
        let value = try collect(query(at: "2026-03-08T20:00:00Z"), store)
        let metric = DashboardDistributionMetric.tag(scopeTag.reference.object, .all)
        let request = try value.drill(.distribution(metric))
        let first = try store.drillDashboard(request, limit: 1, after: nil, cancellation: .init())
        XCTAssertTrue(first.rows.isEmpty)
        XCTAssertNotNil(first.next)
        let all = try refs(metric, value, store, limit: 17)
        XCTAssertEqual(Set(all), expected.union([target.occurrence.reference]))
        XCTAssertEqual(all.count, 203)
        XCTAssertEqual(value.matchingTags, [scopeTag])
        try assertQueryPlan(store)
    }

    private func assertQueryPlan(_ store: TemporaryTaskStore) throws {
        try store.queue.read { db in
            for restricted in [false, true] {
                for continuing in [false, true] {
                    let sql = DashboardDistributionRead.membersSQL(restrictTag: restricted, continuingMember: continuing)
                    let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql,
                        arguments: [library.rawValue.uuidString, "", "", 2]).map { $0["detail"] as String }
                    let index = try XCTUnwrap(plan.first { $0.contains("SEARCH tag_memberships") })
                    XCTAssertTrue(index.contains("sqlite_autoindex_tag_memberships_1"), plan.joined(separator: "\n"))
                    XCTAssertTrue(index.contains("library=?") && index.contains("tag"), index)
                    if restricted { XCTAssertTrue(index.contains("tag=?") && index.contains("member"), index) }
                }
            }
            let sql = DashboardDistributionRead.occurrencesSQL
            let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql,
                arguments: [library.rawValue.uuidString, "", "", 2]).map { $0["detail"] as String }
            XCTAssertTrue(plan.contains { $0.contains("sqlite_autoindex_occurrences_1") && $0.contains("occurrence") })
        }
    }

    private func addExecutions(count: Int, to value: TaskAggregateSnapshot, using fixture: TaskStoreExamples) throws -> Set<OccurrenceRef> {
        let db = try DatabaseQueue(path: fixture.url.path)
        defer { try? db.close() }
        return try db.write { db in
            var references: Set<OccurrenceRef> = []
            for _ in 0..<count {
                let next = try TaskOccurrence(definition: value.definition, id: .fresh(), revision: .fresh())
                let ref = next.reference
                try db.execute(sql: "INSERT INTO occurrences(library,task,occurrence,revision,payload) VALUES (?,?,?,?,?)",
                    arguments: [library.rawValue.uuidString, ref.task.object.rawValue.uuidString, ref.occurrence.rawValue.uuidString,
                                next.revision.rawValue.uuidString, TaskSnapshotCoding.encode(next)])
                try OccurrenceRevisionHistory.reserve(next, in: db)
                references.insert(ref)
            }
            return references
        }
    }

    private func tag(_ index: Int, _ name: String, _ store: TemporaryTaskStore) throws -> LibraryTag {
        let value = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(index), revision: .fresh()), name: name)
        guard case .committed(let receipt) = try store.commitTag(.init(reference: identity(), mutation: .create(value))) else {
            throw TaskPersistenceError.unavailable
        }
        return receipt.output.tag
    }

    private func link(_ tag: LibraryTag, _ object: ObjectRef, kind: TagMemberKind, _ store: TemporaryTaskStore) throws {
        let edge = TagMembership(tag: tag.reference.object, member: .init(object: object, kind: kind),
            id: .fresh(), revision: .fresh(), isLinked: true)
        let edit = TagMembershipEdit(tag: tag.reference, expectedRevision: nil, proposed: edge)
        guard case .committed = try store.commitTag(.init(reference: identity(), mutation: .membership(edit))) else {
            throw TaskPersistenceError.unavailable
        }
    }

    private func lifecycle(_ tag: LibraryTag, recycled: Bool, _ store: TemporaryTaskStore) throws -> LibraryTag {
        let edit = try TagLifecycleEdit(expected: tag.reference, newRevision: .fresh(), isRecycled: recycled,
            effectiveAt: instant("2026-03-08T15:00:00Z"))
        guard case .committed(let receipt) = try store.commitTag(.init(reference: identity(), mutation: .lifecycle(edit))) else {
            throw TaskPersistenceError.unavailable
        }
        return receipt.output.tag
    }

    private func repeating(_ index: Int, anchor: CivilDate, end: CivilDate?, action: TaskRecurrenceChange.Edit?,
                           _ store: TemporaryTaskStore) throws -> ObjectRef {
        let object = DomainExamples.numberedObject(index)
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Rule \(index)", kind: .repeating)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: anchor, pattern: .daily, timing: .allDay(dayCount: 1)), endExclusive: end.map(TaskRecurrenceRule.End.civilDay))
        let request = try TaskRecurrenceCreation(reference: identity(), input: .init(definition: definition, document: document, rule: rule))
        guard case .committed = try store.createRecurringTask(request) else { throw TaskPersistenceError.unavailable }
        if let action {
            let head = try store.readRecurringTask(.definition(object))
            let change = try TaskRecurrenceChange(reference: identity(), task: object, expected: head.commit,
                boundary: .init(track: rule.track, coordinate: .civil(anchor)), edit: action)
            guard case .committed = try store.changeRecurringTask(change) else { throw TaskPersistenceError.unavailable }
        }
        return object
    }

    private func seed(_ index: Int, timing: OccurrenceTiming = .init(), priority: TaskPriority = .unmarked,
                      _ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let original = try TaskAggregateExamples.snapshot(index)
        let definition = try TaskDefinition(reference: original.definition.reference, title: "Task \(index)", kind: .oneTime,
            allowsSkipping: true, priority: priority)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh(), timing: timing)
        let value = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: original.document)
        return try TaskAggregateExamples.output(store.commit(.init(reference: identity(), mutation: .create(value))))
    }

    private func change(_ value: TaskAggregateSnapshot, _ command: OccurrenceCommand, _ store: TemporaryTaskStore) throws
        -> TaskAggregateSnapshot {
        let mutation = try TaskAggregateExamples.state(value, command: command)
        return try TaskAggregateExamples.output(store.commit(.init(reference: identity(), mutation: mutation)))
    }

    private func attach(_ child: TaskAggregateSnapshot, to parent: TaskAggregateSnapshot, _ store: TemporaryTaskStore) throws {
        let object = child.definition.reference.object
        let existing = try store.readTaskRelations(object, limit: 1).assignment
        let request = TaskParentRequest(reference: identity(), child: object, parent: parent.definition.reference.object,
            context: .init(expectedRevision: existing.revision, newRevision: .fresh()))
        guard case .committed = try store.commitTaskParent(request) else { throw TaskPersistenceError.unavailable }
    }

    private func recycle(_ item: TaskAggregateSnapshot, _ store: TemporaryTaskStore) throws {
        let request = try TaskLifecycleRequest(reference: identity(), expected: item.definition.reference, revision: .fresh(),
            recycled: true, effectiveAt: instant("2026-03-08T15:00:00Z"))
        guard case .committed = try store.commitTaskLifecycle(request) else { throw TaskPersistenceError.unavailable }
    }

    private func query(at time: String, zone: String = "UTC") throws -> DashboardQuery {
        try .init(library: library, zone: .init(zone), observedAt: instant(time))
    }

    private func collect(_ query: DashboardQuery, _ store: TemporaryTaskStore) throws -> DashboardSnapshot {
        var cursor: DashboardScanCursor?
        for _ in 0..<80 {
            switch try store.scanDashboard(query, after: cursor, cancellation: .init()) {
            case .scanning(let next):
                XCTAssertNotEqual(next, cursor)
                cursor = next
            case .complete(let value): return value
            }
        }
        throw TaskPersistenceError.unavailable
    }

    private func drill(_ metric: DashboardDistributionMetric, _ value: DashboardSnapshot, _ store: TemporaryTaskStore,
                       limit: Int = 2) throws -> [DashboardRow] {
        let request = try value.drill(.distribution(metric))
        var cursor: DashboardDrillCursor?, rows: [DashboardRow] = []
        for _ in 0..<512 {
            let batch = try store.drillDashboard(request, limit: limit, after: cursor, cancellation: .init())
            rows += batch.rows
            guard let next = batch.next else {
                XCTAssertEqual(rows.count, value.count(.distribution(metric)))
                return rows
            }
            XCTAssertNotEqual(next, cursor)
            cursor = next
        }
        throw TaskPersistenceError.unavailable
    }

    private func refs(_ metric: DashboardDistributionMetric, _ value: DashboardSnapshot, _ store: TemporaryTaskStore,
                      limit: Int = 2) throws -> [OccurrenceRef] {
        try drill(metric, value, store, limit: limit).compactMap {
            if case .execution(let value) = $0 { value.reference } else { nil }
        }
    }

    private func identity() -> CommitRequestRef { .init(library: library, invocation: .fresh(), request: .fresh()) }
    private func day(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 3, day: day) }
    private func instant(_ string: String) throws -> Instant { try .init(XCTUnwrap(ISO8601DateFormatter().date(from: string))) }
}

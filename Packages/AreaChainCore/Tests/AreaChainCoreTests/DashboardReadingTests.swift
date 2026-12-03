import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class DashboardReadingTests: XCTestCase {
    private var library: LibraryID { DomainExamples.scope.library }

    func testCurrentPlanAndActualCompletionUseDifferentDaysAcrossZonesAndReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let span = try seed(1, .allDay(.init(start: day(8), inclusiveEnd: day(9))), in: store)
        let skipped = try change(seed(2, todayPlan(), in: store), .skip, in: store)
        let cancelled = try change(seed(3, todayPlan(), in: store), .cancel, in: store)
        let unknown = try change(seed(4, todayPlan(), in: store), .complete, time: .unknown, in: store)
        _ = try change(seed(5, .unscheduled, in: store), .complete, time: .known(DomainExamples.instant(-1e13)), in: store)
        let completed = try change(span, .complete, time: .known(instant("2026-03-09T00:15:00Z")), in: store)

        let initial = try snapshot(in: store)
        XCTAssertEqual(initial.anchor.query.trendDays.count, 7)
        XCTAssertEqual(initial.anchor.query.completionDays.count, 365)
        let yesterday = DashboardPlanScope.day(try day(8)), today = DashboardPlanScope.day(try day(9))
        XCTAssertEqual(initial.count(.plan(yesterday, .planned)), 1)
        XCTAssertEqual(initial.count(.plan(yesterday, .completed)), 1)
        XCTAssertEqual(initial.count(.plan(today, .planned)), 4)
        XCTAssertEqual(initial.count(.plan(today, .processed)), 4)
        XCTAssertEqual(initial.count(.plan(today, .completed)), 2)
        XCTAssertEqual(initial.count(.plan(.trend, .planned)), 4)
        XCTAssertEqual(try executions(.plan(today, .skipped), in: initial, store: store), [skipped.occurrence.reference])
        XCTAssertEqual(try executions(.plan(today, .cancelled), in: initial, store: store), [cancelled.occurrence.reference])
        XCTAssertEqual(try executions(.unknownCompletion, in: initial, store: store), [unknown.occurrence.reference])
        XCTAssertEqual(initial.count(.completion(try day(8))), 0)
        XCTAssertEqual(try executions(.completion(try day(9)), in: initial, store: store), [span.occurrence.reference])

        let pacific = try snapshot(zone: "America/Los_Angeles", in: store)
        XCTAssertEqual(pacific.anchor.query.today, try day(8))
        XCTAssertEqual(try executions(.completion(try day(8)), in: pacific, store: store), [span.occurrence.reference])
        XCTAssertEqual(pacific.count(.completion(nil)), 1)
        // 重开后原完成留在历史，只从当前完成活动移除。
        let reopened = try change(completed, .reopen, in: store)
        XCTAssertEqual(reopened.occurrence.facts.map(\.command), [.complete, .reopen])
        let latest = try snapshot(in: store)
        XCTAssertEqual(latest.count(.completion(nil)), 0)
        XCTAssertEqual(latest.count(.unknownCompletion), 1)
        XCTAssertEqual(latest.count(.plan(today, .processed)), 3)
    }

    func testRootScopeRemainsSeparateFromDirectChildrenAfterRecyclingAParent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let top = try seed(1, todayPlan(), in: store)
        let child = try seed(2, todayPlan(), in: store)
        let grandchild = try seed(3, todayPlan(), in: store)
        _ = try change(child, .complete, in: store)
        try attach(child, to: top, in: store)
        try attach(grandchild, to: child, in: store)
        let first = try snapshot(in: store)
        let topMetric = DashboardMetric.plan(.day(try day(9)), .planned)
        XCTAssertEqual(try executions(topMetric, in: first, store: store), [top.occurrence.reference])
        XCTAssertEqual(try executions(.plan(.childrenToday, .completed), in: first, store: store), [child.occurrence.reference])
        XCTAssertEqual(first.count(.plan(.childrenToday, .planned)), 1)
        XCTAssertEqual(first.count(.completion(nil)), 0)

        let recycle = try TaskLifecycleRequest(reference: identity(), expected: top.definition.reference,
            revision: .fresh(), recycled: true, effectiveAt: instant("2026-03-09T02:00:00Z"))
        guard case .committed = try store.commitTaskLifecycle(recycle) else { return XCTFail("预期回收父定义") }
        let second = try snapshot(in: store)
        XCTAssertEqual(second.count(topMetric), 0)
        XCTAssertEqual(second.count(.plan(.childrenToday, .planned)), 0)
        XCTAssertEqual(second.count(.completion(nil)), 0)
        XCTAssertEqual(try store.readTaskRelations(child.definition.reference.object, limit: 1).assignment.parent, top.definition.reference.object)
        XCTAssertNotNil(try store.readTask(child.occurrence.reference))
    }

    func testMoreThanOneScanPageOfIndependentExecutionsAndUnresolvedPlansRemainsReadOnly() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let anchor = try instant("2026-03-09T00:00:00Z"), end = try instant("2026-03-09T08:40:00Z")
        let series = try repeatTask(100, schedule: .elapsed(anchor: anchor, everySeconds: 60, timing: .point),
            zone: "UTC", end: .instant(end), store: store)
        let gap = try repeatTask(101, schedule: .calendar(anchor: day(8), pattern: .daily, timing: .interval(
            start: .init(hour: 2, minute: 10), end: .init(hour: 2, minute: 40), endDayOffset: 0)),
            zone: "America/New_York", end: .civilDay(day(9)), store: store)
        let history = try store.readBusinessHistory().total
        let value = try snapshot(in: store)
        let metric = DashboardMetric.plan(.day(try day(9)), .planned)
        let rows = try drill(metric, in: value, store: store, limit: 29)
        let refs = rows.compactMap { if case .execution(let item) = $0 { item.reference } else { nil } }
        XCTAssertEqual(rows.count, 520)
        XCTAssertEqual(Set(refs).count, 520)
        XCTAssertTrue(refs.allSatisfy { $0.task == series })
        for ref in [refs.first, refs.last].compactMap({ $0 }) { XCTAssertNil(try store.readTask(ref)) }
        let upcoming = try XCTUnwrap(value.attention.first { $0.lane == .upcoming })
        XCTAssertTrue(upcoming.hasContinuation)
        XCTAssertTrue(upcoming.titles.isEmpty)
        let range = try OccurrencePlanRange(dates: .singleDay(day(9)), zone: .init("UTC"))
        var original: [OccurrenceRef] = [], cursor: TaskPlanRangeCursor?
        repeat {
            let page = try store.listTaskPlans(in: range, limit: 71, after: cursor)
            original += page.items.map(\.reference)
            cursor = page.next
        } while cursor != nil
        XCTAssertEqual(refs, original)
        XCTAssertEqual(value.count(metric), 520)
        XCTAssertEqual(value.count(.plan(.trend, .unresolved)), 1)
        XCTAssertEqual(try executions(.plan(.trend, .unresolved), in: value, store: store).map(\.task), [gap])
        XCTAssertEqual(try store.readBusinessHistory().total, history)
    }

    func testRecentCreationUsesActualTimeAcrossAllThreeTypesAndLimitsOnlyPreview() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let observation = try DomainExamples.instant(120)
        let query = try DashboardQuery(library: library, zone: .init("UTC"), observedAt: observation)
        let old = try RecordPersistenceExamples.snapshot(200, created: -40 * 86_400)
        _ = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.create(old))))
        var expected: [ObjectRevisionRef] = []
        for index in 0..<105 {
            let value = try RecordPersistenceExamples.snapshot(index, title: "Record \(index)", created: Double(index))
            XCTAssertNotEqual(value.metadata.day, query.today)
            _ = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.create(value))))
            expected.append(value.metadata.reference)
        }
        let staged = try ResourceExamples.stage(store)
        let resource = try ResourceExamples.output(store.commitResource(staged.0))
        let link = try BookmarkSnapshot(reference: .init(object: DomainExamples.numberedObject(900), revision: .fresh()),
            url: "https://example.test/saved", title: "Link", notes: "", createdAt: observation, modifiedAt: observation)
        guard case .committed = try store.commitBookmark(.init(reference: identity(), mutation: .create(link))) else {
            return XCTFail("预期收藏创建")
        }
        let value = try collect(query, in: store)
        XCTAssertEqual(value.count(.recent(.record)), 105)
        XCTAssertEqual(value.count(.recent(.resource)), 1)
        XCTAssertEqual(value.count(.recent(.bookmark)), 1)
        XCTAssertEqual(value.recent.count, 12)
        XCTAssertEqual(value.recent.first?.revision, link.reference)
        XCTAssertEqual(Set(try drill(.recent(.record), in: value, store: store, limit: 20).compactMap(contentRevision)), Set(expected))
        XCTAssertEqual(try drill(.recent(.resource), in: value, store: store).compactMap(contentRevision), [resource.metadata.reference])
        XCTAssertEqual(try drill(.recent(.bookmark), in: value, store: store).compactMap(contentRevision), [link.reference])
    }

    func testEmptyCountsAndStaleQueryOrConnectionNeverCompleteAsAnEmptyResult() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), external = try fixture.open()
        defer { try? store.close(); try? external.close() }
        let query = try DashboardQuery(library: library, zone: .init("UTC"), observedAt: instant("2026-03-09T03:00:00Z"))
        let result = try store.scanDashboard(query, after: nil, cancellation: .init())
        guard case .scanning(let cursor) = result else { return XCTFail("第一次扫描不代表完整覆盖") }
        let empty = try collect(query, in: store)
        XCTAssertEqual(empty.count(.plan(.day(query.today), .planned)), 0)
        XCTAssertTrue(try drill(.completion(nil), in: empty, store: store).isEmpty)
        XCTAssertTrue(try drill(.plan(.trend, .planned), in: empty, store: store).isEmpty)
        let changed = try DashboardQuery(library: library, zone: .init("America/Los_Angeles"), observedAt: query.observedAt)
        XCTAssertThrowsError(try store.scanDashboard(changed, after: cursor, cancellation: .init())) {
            XCTAssertEqual($0 as? DashboardReadError, .queryMismatch)
        }
        XCTAssertThrowsError(try external.checkDashboard(empty.anchor, cancellation: .init())) {
            XCTAssertEqual($0 as? DashboardReadError, .stale)
        }
        let stop = ContentSearchCancellation(); stop.cancel()
        XCTAssertThrowsError(try store.scanDashboard(query, after: cursor, cancellation: stop)) {
            XCTAssertEqual($0 as? ContentSearchError, .cancelled)
        }
        _ = try seed(90, todayPlan(), in: external)
        XCTAssertThrowsError(try store.scanDashboard(query, after: cursor, cancellation: .init())) {
            XCTAssertEqual($0 as? DashboardReadError, .stale)
        }
        XCTAssertThrowsError(try drill(.plan(.trend, .planned), in: empty, store: store)) {
            XCTAssertEqual($0 as? DashboardReadError, .stale)
        }
    }

    private func contentRevision(_ row: DashboardRow) -> ObjectRevisionRef? {
        if case .recent(let value) = row { return value.revision }
        return nil
    }

    private func day(_ value: Int) throws -> CivilDate { try .init(year: 2026, month: 3, day: value) }
    private func todayPlan() throws -> OccurrencePlan { try .allDay(.singleDay(day(9))) }

    private func instant(_ value: String) throws -> Instant {
        try .init(XCTUnwrap(ISO8601DateFormatter().date(from: value)))
    }

    private func identity() -> CommitRequestRef { .init(library: library, invocation: .fresh(), request: .fresh()) }

    private func seed(_ index: Int, _ plan: OccurrencePlan, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let base = try TaskAggregateExamples.snapshot(index, title: "Task \(index)")
        let definition = try TaskDefinition(reference: base.definition.reference, title: base.definition.title, kind: .oneTime,
            allowsSkipping: true)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh(), timing: .init(plan: plan))
        let value = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: base.document)
        return try TaskAggregateExamples.output(store.commit(.init(reference: identity(), mutation: .create(value))))
    }

    private func change(_ value: TaskAggregateSnapshot, _ command: OccurrenceCommand,
                        time: FactTime? = nil, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let at = try instant("2026-03-09T02:00:00Z")
        let fact = OccurrenceFactInput(occurredAt: time ?? .known(at), recordedAt: at, source: .imported)
        let change = TaskAggregateStateEdit(reference: value.occurrence.reference, command: command,
            context: .init(expectedRevision: value.occurrence.revision, newRevision: .fresh()), fact: fact)
        return try TaskAggregateExamples.output(store.commit(.init(reference: identity(), mutation: .state(change))))
    }

    private func attach(_ child: TaskAggregateSnapshot, to parent: TaskAggregateSnapshot, in store: TemporaryTaskStore) throws {
        let object = child.definition.reference.object
        let existing = try store.readTaskRelations(object, limit: 1).assignment
        let request = TaskParentRequest(reference: identity(), child: object, parent: parent.definition.reference.object,
            context: .init(expectedRevision: existing.revision, newRevision: .fresh()))
        guard case .committed = try store.commitTaskParent(request) else { return XCTFail("预期建立直接归属") }
    }

    private func repeatTask(_ index: Int, schedule: TaskRecurrenceRule.Schedule, zone: String,
                            end: TaskRecurrenceRule.End, store: TemporaryTaskStore) throws -> ObjectRef {
        let object = DomainExamples.numberedObject(index)
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Repeat \(index)", kind: .repeating)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init(zone), schedule: schedule, endExclusive: end)
        let create = try TaskRecurrenceCreation(reference: identity(), input: .init(definition: definition, document: document, rule: rule))
        guard case .committed = try store.createRecurringTask(create) else { throw TaskPersistenceError.unavailable }
        return object
    }

    private func snapshot(zone: String = "UTC", in store: TemporaryTaskStore) throws -> DashboardSnapshot {
        let query = try DashboardQuery(library: library, zone: .init(zone), observedAt: instant("2026-03-09T03:00:00Z"))
        return try collect(query, in: store)
    }

    private func collect(_ query: DashboardQuery, in store: TemporaryTaskStore) throws -> DashboardSnapshot {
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

    private func drill(_ metric: DashboardMetric, in snapshot: DashboardSnapshot, store: TemporaryTaskStore,
                       limit: Int = 30) throws -> [DashboardRow] {
        let drill = try snapshot.drill(metric)
        var cursor: DashboardDrillCursor?, rows: [DashboardRow] = []
        repeat {
            let page = try store.drillDashboard(drill, limit: limit, after: cursor, cancellation: .init())
            XCTAssertTrue(page.next == nil || page.next != cursor)
            XCTAssertLessThanOrEqual(page.rows.count, limit)
            rows += page.rows
            cursor = page.next
        } while cursor != nil
        XCTAssertEqual(rows.count, snapshot.count(metric))
        return rows
    }

    private func executions(_ metric: DashboardMetric, in snapshot: DashboardSnapshot, store: TemporaryTaskStore) throws -> [OccurrenceRef] {
        try drill(metric, in: snapshot, store: store).compactMap { if case .execution(let item) = $0 { item.reference } else { nil } }
    }
}

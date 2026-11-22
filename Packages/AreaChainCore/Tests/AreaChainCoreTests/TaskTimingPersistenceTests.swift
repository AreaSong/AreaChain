import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskTimingPersistenceTests: XCTestCase {
    func testDeadlineOnlyPreservesPriorKindsRemindersAndCompletionThroughReopen() throws {
        let day = try CivilDate(year: 2026, month: 11, day: 1)
        let zone = try PlanningTimeZone("America/New_York")
        let reminder = try DomainExamples.instant(150)
        let plans: [OccurrencePlan] = try [.allDay(.singleDay(day)), .point(.init(instant: reminder, timeZone: zone))]
        for plan in plans {
            let f = try TaskStoreExamples(), store = try f.open()
            let item = try seed(store, timing: .init(plan: plan, reminders: [reminder]))
            let completed = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(item, command: .complete))))
            let deadline = OccurrenceDeadline.date(day, timeZone: zone)
            let edited = try TaskAggregateExamples.output(store.commit(request(completed, patch: .init(deadline: .set(deadline)))))
            XCTAssertEqual(edited.occurrence.reference, item.occurrence.reference)
            XCTAssertEqual(edited.occurrence.timing, .init(plan: plan, deadline: deadline, reminders: [reminder]))
            XCTAssertEqual(edited.occurrence.state, .completed)
            XCTAssertEqual(edited.occurrence.facts, completed.occurrence.facts)
            XCTAssertEqual(edited.definition, completed.definition)
            XCTAssertEqual(edited.document, completed.document)
            try store.close()
            let reopened = try f.open(); defer { try? reopened.close() }
            XCTAssertEqual(try reopened.readTask(item.occurrence.reference), edited)
        }
    }

    func testSingleCASRejectsAllPublishedRevisionReuseAndKeepsOriginalResults() throws {
        let f = try TaskStoreExamples(), store = try f.open(); defer { try? store.close() }
        let item = try seed(store)
        let first = ObjectRevision.fresh(), second = ObjectRevision.fresh()
        let firstChange = OccurrenceEditContext(expectedRevision: item.occurrence.revision, newRevision: first)
        _ = try store.applyOccurrence(item.occurrence.reference, command: .complete, context: firstChange, fact: DomainExamples.fact(500))
        let secondChange = OccurrenceEditContext(expectedRevision: first, newRevision: second)
        _ = try store.applyOccurrence(item.occurrence.reference, command: .reopen, context: secondChange, fact: DomainExamples.fact(600))
        let baseline = try XCTUnwrap(store.readTask(item.occurrence.reference))
        let interval = try PlannedInterval(start: DomainExamples.instant(100), endExclusive: DomainExamples.instant(300),
            timeZone: PlanningTimeZone("Asia/Shanghai"))
        let patch = OccurrenceTimingPatch(plan: .set(interval), deadline: .set(.instant(interval.start)))
        let reused = request(baseline, patch: patch, revision: first)
        XCTAssertEqual(try store.commit(reused), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolve(reused.reference))
        let stale = request(item, patch: patch)
        XCTAssertEqual(try store.commit(stale), .rejected(.expectedStateMismatch))
        let publish = request(baseline, patch: patch)
        let changed = try TaskAggregateExamples.output(store.commit(publish))
        let noChange = request(changed, patch: patch)
        guard case .noChange(let receipt) = try store.commit(noChange) else { return XCTFail("相同时间应为 noChange") }
        XCTAssertEqual(receipt.output, changed)
        XCTAssertEqual(try revisions(store), 4)
        let clearPlan = try TaskAggregateExamples.output(store.commit(request(changed, patch: .init(plan: .clear))))
        XCTAssertEqual(clearPlan.occurrence.timing, .init(deadline: patch.applying(to: .init()).deadline))
        let cleared = try TaskAggregateExamples.output(store.commit(request(clearPlan, patch: .init(deadline: .clear))))
        XCTAssertEqual(cleared.occurrence.timing, .init())
        XCTAssertEqual(cleared.occurrence.facts, baseline.occurrence.facts)
        XCTAssertEqual(try TaskAggregateExamples.output(store.commit(publish)), changed)
        XCTAssertEqual(try TaskAggregateExamples.output(XCTUnwrap(store.resolve(noChange.reference))), changed)
        XCTAssertEqual(try store.readTask(cleared.occurrence.reference), cleared)
        XCTAssertEqual(try revisions(store), 6)
        let primitiveReuse = OccurrenceEditContext(expectedRevision: cleared.occurrence.revision, newRevision: changed.occurrence.revision)
        XCTAssertThrowsError(try store.applyOccurrence(cleared.occurrence.reference, command: .complete,
            context: primitiveReuse, fact: DomainExamples.fact(700))) { XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision) }
    }

    func testFailedOccurrenceWriteRollsBackReservedRevisionAndRequest() throws {
        let f = try TaskStoreExamples(), store = try f.open(); defer { try? store.close() }
        let item = try seed(store)
        let patch = OccurrenceTimingPatch(deadline: .set(.instant(try DomainExamples.instant(200))))
        let failed = request(item, patch: patch)
        try store.queue.write { try $0.execute(sql: """
            CREATE TEMP TRIGGER abort_timing BEFORE UPDATE ON occurrences
            BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
            """) }
        XCTAssertThrowsError(try store.commit(failed))
        XCTAssertEqual(try revisions(store), 1)
        XCTAssertNil(try store.resolve(failed.reference))
        XCTAssertEqual(try store.readTask(item.occurrence.reference), item)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER abort_timing") }
        let saved = try TaskAggregateExamples.output(store.commit(failed))
        XCTAssertNotEqual(saved.occurrence.revision, item.occurrence.revision)
        XCTAssertEqual(try revisions(store), 2)
    }

    func testTimingRequestsUseFormatTwoAndRejectMislabeledPayloads() throws {
        let item = try TaskAggregateExamples.snapshot()
        let patch = OccurrenceTimingPatch(plan: .clear, deadline: .set(.instant(try DomainExamples.instant(200))))
        let original = request(item, patch: patch)
        let data = try TaskAggregateCoding.encode(original)
        XCTAssertEqual(try TaskAggregateCoding.request(from: data), original)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        let timingFormat = try XCTUnwrap(json.range(of: "\"format\":2"))
        XCTAssertThrowsError(try TaskAggregateCoding.request(from: Data(json.replacingCharacters(in: timingFormat, with: "\"format\":1").utf8)))
        let previous = TaskAggregateExamples.request(.create(item))
        let old = try XCTUnwrap(String(data: TaskAggregateCoding.encode(previous), encoding: .utf8))
        let originalFormat = try XCTUnwrap(old.range(of: "\"format\":1"))
        XCTAssertThrowsError(try TaskAggregateCoding.request(from: Data(old.replacingCharacters(in: originalFormat, with: "\"format\":2").utf8)))
    }

    func testFormatOneBytesMatchPublishedPredecessorForCreateEditAndState() throws {
        let samples = try formatOneSamples()
        // 由同一输入在 eedb403 的真实 SQLite 请求记录取出的精确字节摘要。
        let golden = [
            "8143c4c7a7e16f9c8dd5445d9da66fee571af04bb112e3ec70eb144e7632d17d",
            "62a52193dbafef3778f75ddc58343907595822f15bc54b8b5d5929613217738f",
            "27a4f38a554ae1a14d3bb6a2336a3e14ad9b1077e9dfa7245e97eede835a1822"
        ]
        let bytes = try samples.map(TaskAggregateCoding.encode)
        XCTAssertEqual(bytes.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }, golden)
        XCTAssertEqual(try bytes.map(TaskAggregateCoding.request(from:)), samples)
    }

    private func revisions(_ store: TemporaryTaskStore) throws -> Int? {
        try store.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM occurrence_revisions") }
    }

    private func seed(_ store: TemporaryTaskStore, timing: OccurrenceTiming = .init()) throws -> TaskAggregateSnapshot {
        let prototype = try TaskAggregateExamples.snapshot()
        let occurrence = try TaskOccurrence(definition: prototype.definition, id: prototype.occurrence.reference.occurrence,
            revision: prototype.occurrence.revision, timing: timing)
        let item = try TaskAggregateSnapshot(definition: prototype.definition, occurrence: occurrence, document: prototype.document)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(item))))
    }

    private func request(_ item: TaskAggregateSnapshot, patch: OccurrenceTimingPatch,
                         revision: ObjectRevision = .fresh()) -> LocalTaskRequest {
        TaskAggregateExamples.request(.timing(.init(reference: item.occurrence.reference, patch: patch,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: revision))))
    }

    private func formatOneSamples() throws -> [LocalTaskRequest] {
        func id(_ value: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", value))! }
        let library = LibraryID(rawValue: id(1)), object = ObjectRef(library: library, object: .init(rawValue: id(2)))
        let definition = try TaskDefinition(reference: .init(object: object, revision: .init(rawValue: id(3))), title: "Format 1", kind: .oneTime)
        let zone = try PlanningTimeZone("Asia/Shanghai")
        let start = try Instant(Date(timeIntervalSinceReferenceDate: 100)), end = try Instant(Date(timeIntervalSinceReferenceDate: 200))
        let interval = try PlannedInterval(start: start, endExclusive: end, timeZone: zone)
        let day = try CivilDate(year: 2026, month: 11, day: 22)
        let timing = OccurrenceTiming(plan: .interval(interval), deadline: .date(day, timeZone: zone), reminders: [end])
        let occurrence = try TaskOccurrence(definition: definition, id: .init(rawValue: id(4)), revision: .init(rawValue: id(5)), timing: timing)
        let owner = DocumentOwner(object: object, kind: .taskDescription), block = BodyBlockID(rawValue: id(7))
        let document = try ContentDocument(owner: owner, revision: .init(rawValue: id(6)),
            blocks: [ContentBlock(id: block, content: .paragraph("Format 1 body"))])
        let snapshot = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: document)
        let edit = TaskAggregateEdit(reference: occurrence.reference, title: "Edited format 1", expectedDefinition: definition.reference.revision,
            newDefinition: .init(rawValue: id(8)),
            documentContext: .init(owner: owner, expectedRevision: document.revision, newRevision: .init(rawValue: id(9))),
            documentEdits: [.replaceText(block, "Edited format 1 body")])
        let state = TaskAggregateStateEdit(reference: occurrence.reference, command: .complete,
            context: .init(expectedRevision: occurrence.revision, newRevision: .init(rawValue: id(10))),
            fact: .init(occurredAt: .known(end), recordedAt: end, source: .user))
        let mutations: [LocalTaskMutation] = [.create(snapshot), .edit(edit), .state(state)]
        return mutations.enumerated().map { index, mutation in
            .init(reference: .init(library: library, invocation: .init(rawValue: id(11)), request: .init(rawValue: id(12 + index))),
                mutation: mutation)
        }
    }
}

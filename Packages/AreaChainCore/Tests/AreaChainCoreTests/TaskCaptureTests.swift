import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskCaptureTests: XCTestCase {
    func testCaptureDeduplicatesNamesAndReplaysOriginalChoicesAfterReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let existing = try makeTag("Tràvel")
        _ = try store.commitTag(.init(reference: ref(), mutation: .create(existing)))
        let initial = try TaskAggregateExamples.snapshot(30, title: "Captured itinerary", body: "Literal #body")
        let definition = try TaskDefinition(reference: initial.definition.reference, title: initial.definition.title, kind: .oneTime, priority: .urgent)
        let plan = try ZonedInstant(instant: DomainExamples.instant(300), timeZone: PlanningTimeZone("Asia/Shanghai"))
        let timing = try OccurrenceTiming(plan: .point(plan), deadline: .instant(DomainExamples.instant(600)),
                                          reminders: [DomainExamples.instant(290)])
        let occurrence = try TaskOccurrence(definition: definition, id: initial.occurrence.reference.occurrence,
                                            revision: initial.occurrence.revision, timing: timing)
        let task = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: initial.document)
        let request = LocalTaskCaptureRequest(reference: ref(), task: task, tagNames: [" ＴＲÀＶＥＬ ", "Planning", "tra\u{0300}vel"])
        let original = try committed(store.commitTaskCapture(request))
        XCTAssertEqual(original.output.task.output, task)
        XCTAssertEqual(original.output.tags.map(\.attachment.output.tag.name), ["Tràvel", "Planning"])
        XCTAssertNil(original.output.tags[0].creation)
        XCTAssertEqual(original.output.tags[1].creation?.output.tag.reference, request.tags[1].candidate)
        XCTAssertEqual(original.output.tags.map(\.attachment.output.membership?.id), [request.tags[0].relation, request.tags[1].relation])
        let query = ContentSearchQuery(library: request.reference.library, text: task.definition.title)
        let results = try store.search(.init(query: query), cancellation: .init())
        XCTAssertEqual(results.hit(for: task.definition.reference.object)?.object, task.definition.reference)
        XCTAssertEqual(try store.tags(on: request.member, limit: 10, after: nil).items.count, 2)
        XCTAssertEqual(try store.readBusinessHistory().events.count, 5)
        XCTAssertEqual(try store.commit(request.taskCreation), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolve(request.child(request.taskRequest)), .rejected(.requestIdentityMismatch))
        for id in request.tags.flatMap({ [$0.createRequest, $0.linkRequest] }) {
            XCTAssertEqual(try store.resolveTag(request.child(id)), .rejected(.requestIdentityMismatch))
            XCTAssertEqual(try store.resolveTaskCapture(request.child(id)), .rejected(.requestIdentityMismatch))
        }
        XCTAssertEqual(try store.commitTag(.init(reference: request.reference, mutation: .create(makeTag("Wrong")))),
                       .rejected(.requestIdentityMismatch))
        let changed = LocalTaskCaptureRequest(reference: request.reference, task: task, taskRequest: request.taskRequest,
                                              tags: Array(request.tags.reversed()))
        XCTAssertEqual(try store.commitTaskCapture(changed), .rejected(.requestIdentityMismatch))
        let retired = try retire(existing, on: store)
        _ = try store.commitTag(.init(reference: ref(), mutation: .rename(.init(expected: retired.reference,
                                    newRevision: .fresh(), name: "Former"))))
        let replacement = try makeTag(existing.name)
        _ = try store.commitTag(.init(reference: ref(), mutation: .create(replacement)))
        let facts = try store.readBusinessHistory().events
        try store.close()

        let reopened = try fixture.open()
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.resolveTaskCapture(request.reference), .alreadyCommitted(original))
        XCTAssertEqual(try reopened.commitTaskCapture(request), .alreadyCommitted(original))
        XCTAssertEqual(try reopened.readTag(.name(existing.name)), replacement)
        XCTAssertEqual(try reopened.readTask(task.occurrence.reference), task)
        XCTAssertEqual(try reopened.tags(on: request.member, limit: 10, after: nil).items.map(\.name), ["Planning"])
        XCTAssertEqual(try reopened.readBusinessHistory().events, facts)
    }

    func testConcurrentNormalizedNameCreatesOneTagAndKeepsTombstoneEdge() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let before = try capture(30, ["Café"])
        let original = try committed(first.commitTaskCapture(before)).output.tags[0].attachment.output
        let edge = try XCTUnwrap(original.membership)
        let retired = try retire(original.tag, on: first)
        let attempts = [try capture(31, ["CAFÉ"]), try capture(32, ["Ｃａｆｅ\u{0301}"])]
        let values = awaitCommits(on: [first, second], requests: attempts)

        let receipts = try values.map { try committed($0.get()) }
        XCTAssertEqual(receipts.count, 2)
        XCTAssertEqual(receipts.flatMap(\.output.tags).compactMap(\.creation).count, 1)
        let chosen = try XCTUnwrap(first.readTag(.name("café")))
        XCTAssertNotEqual(chosen.reference.object, retired.reference.object)
        XCTAssertTrue(receipts.allSatisfy { $0.output.tags[0].attachment.output.tag == chosen })
        XCTAssertEqual(try second.tagMembers(chosen.reference.object, limit: 10, after: nil).items.count, 2)
        XCTAssertEqual(try first.readTag(.reference(retired.reference.object)), retired)
        let saved = try first.queue.read { db in
            try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM tag_memberships WHERE tag=?",
                                       arguments: [retired.reference.object.object.rawValue.uuidString]))
        }
        XCTAssertEqual(try TagRows.membership(saved, scope: DomainExamples.scope), edge)
    }

    func testSecondAttachmentFailureRollsBackAllEffectsAndDoesNotPublishTheParent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let request = try capture(30, ["One", "Two"])
        let failingID = request.tags[1].relation.rawValue.uuidString
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER drop_second_link BEFORE INSERT ON tag_memberships
                WHEN NEW.relation = '\(failingID)' BEGIN SELECT RAISE(ABORT, 'synthetic second attachment failure'); END
                """)
        }
        XCTAssertThrowsError(try store.commitTaskCapture(request))
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER drop_second_link") }
        XCTAssertEqual(try counts(store), [0, 0, 0, 0, 0, 0, 0])
        XCTAssertNil(try store.resolveTaskCapture(request.reference))
        XCTAssertNil(try store.readTask(request.task.occurrence.reference))
        _ = try committed(store.commitTaskCapture(request))
        XCTAssertEqual(try counts(store), [1, 2, 2, 5, 5, 1, 5])
    }

    func testObjectAndRequestCollisionsDoNotClaimAnyChildIdentity() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let existing = try makeTag("Existing")
        let create = LocalTagRequest(reference: ref(), mutation: .create(existing))
        _ = try store.commitTag(create)
        let request = try capture(30, ["First", "Second"])
        let draft = request.tags[1]
        let collision = TaskCaptureTagDraft(name: draft.name, candidate: existing.reference, createRequest: draft.createRequest,
                                           linkRequest: draft.linkRequest, relation: draft.relation, relationRevision: draft.relationRevision)
        let bad = LocalTaskCaptureRequest(reference: request.reference, task: request.task, taskRequest: request.taskRequest,
                                          tags: [request.tags[0], collision])
        XCTAssertEqual(try store.commitTaskCapture(bad), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveTaskCapture(bad.reference))

        let crossKind = LocalTaskCaptureRequest(reference: create.reference, task: request.task, tagNames: ["New"])
        XCTAssertEqual(try store.commitTaskCapture(crossKind), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveTaskCapture(create.reference), .rejected(.requestIdentityMismatch))
        let prepared = try CaptureExamples.input()
        let reserved = try CaptureExamples.prepared(store.prepareCapturedImport(prepared, bytes: CaptureExamples.Source()))
        let claim = LocalTaskCaptureRequest(reference: prepared.reference, task: request.task, tagNames: [])
        XCTAssertEqual(try store.commitTaskCapture(claim), .rejected(.requestIdentityMismatch))
        let object = ObjectRevisionRef(object: reserved.request.mutation.target, revision: .fresh())
        let tagClaim = TaskCaptureTagDraft(name: draft.name, candidate: object, createRequest: draft.createRequest,
                                           linkRequest: draft.linkRequest, relation: draft.relation, relationRevision: draft.relationRevision)
        let claimed = LocalTaskCaptureRequest(reference: request.reference, task: request.task, taskRequest: request.taskRequest, tags: [tagClaim])
        XCTAssertEqual(try store.commitTaskCapture(claimed), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try counts(store), [0, 1, 0, 1, 1, 0, 0])
        _ = try committed(store.commitTaskCapture(request))
    }

    func testCaptureAndOCRCannotTakeEachOthersTargetIdentity() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let result = try OCRExamples.result(job.definition, ordinal: 0)
        let completed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .recordPage(ordinal: 0, result: result))))
        let reserved = try capture(30, ["Captured"])
        let toBePublished = OCRStoreExamples.change(completed, edit: .bindTarget(.task(reserved.taskCreation)))
        let bound = try OCRStoreExamples.output(store.commitOCR(toBePublished))
        XCTAssertEqual(try store.commitTaskCapture(reserved), .rejected(.requestIdentityMismatch))
        let sameObject = LocalTaskCaptureRequest(reference: ref(), task: reserved.task, tagNames: ["Other"])
        XCTAssertEqual(try store.commitTaskCapture(sameObject), .rejected(.requestIdentityMismatch))
        XCTAssertNil(try store.resolveTaskCapture(reserved.reference))
        XCTAssertNil(try store.readTask(reserved.task.occurrence.reference))

        let unrelated = try capture(31, ["Actual"])
        _ = try committed(store.commitTaskCapture(unrelated))
        let changed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(bound, edit: .revisePage(ordinal: 0, text: "Revised"))))
        let denied = OCRStoreExamples.change(changed, edit: .bindTarget(.task(unrelated.taskCreation)))
        XCTAssertEqual(try store.commitOCR(denied), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveOCR(denied.reference))
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), changed)
    }

    func testBudgetCountsOriginalNamesIncludingDuplicates() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let limit = LocalTaskCaptureRequest.maximumTagDrafts
        let tooMany = try capture(30, Array(repeating: "Repeated", count: limit + 1))
        XCTAssertEqual(try store.commitTaskCapture(tooMany), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveTaskCapture(tooMany.reference))
        let allowed = try capture(31, Array(repeating: "Repeated", count: limit))
        let result = try committed(store.commitTaskCapture(allowed))
        XCTAssertEqual(result.output.tags.count, 1)
        XCTAssertEqual(try counts(store), [1, 1, 1, 3, 3, 1, limit * 2 + 1])
    }

    func testRemovingTailCaptureAndItsMappingDoesNotReleaseReservedRequests() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let request = try capture(30, ["Owned"])
        _ = try committed(store.commitTaskCapture(request))
        try store.queue.write { db in
            try db.execute(sql: "DELETE FROM task_capture_children; DELETE FROM task_captures")
        }
        XCTAssertThrowsError(try store.resolveTaskCapture(request.reference)) { error in
            XCTAssertEqual(error as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertThrowsError(try store.commit(request.taskCreation)) { error in
            XCTAssertEqual(error as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testRemovingLastTagFromParentInputsAndMappingCannotDisownActualRequests() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let request = try capture(30, ["Retained", "Orphaned"])
        let receipt = try committed(store.commitTaskCapture(request))
        _ = try retire(receipt.output.tags[1].attachment.output.tag, on: store)
        let shortened = LocalTaskCaptureRequest(reference: request.reference, task: request.task, taskRequest: request.taskRequest,
                                                tags: [request.tags[0]])
        let removed = request.tags[1]
        try store.queue.write { db in
            try db.execute(sql: "UPDATE task_captures SET input=?", arguments: [try TaskCaptureCoding.encode(shortened)])
            try db.execute(sql: "DELETE FROM task_capture_children WHERE child_request IN (?,?)",
                           arguments: [removed.createRequest.rawValue.uuidString, removed.linkRequest.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolveTaskCapture(request.reference)) { error in
            XCTAssertEqual(error as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertThrowsError(try store.resolveTag(request.child(removed.linkRequest))) { error in
            XCTAssertEqual(error as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testBusyCommitLeavesNoResultAndCanRetrySameInput() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let reading = DispatchGroup()
        DispatchQueue.global().async(group: reading) {
            try? reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks")
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        defer { release.signal(); reading.wait(); try? reader.close(); try? store.close() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        let request = try capture(30, ["One", "Two"])
        XCTAssertEqual(try store.commitTaskCapture(request), .indeterminate(request.reference))
        release.signal()
        XCTAssertEqual(reading.wait(timeout: .now() + 5), .success)
        XCTAssertNil(try store.resolveTaskCapture(request.reference))
        XCTAssertEqual(try counts(store), [0, 0, 0, 0, 0, 0, 0])
        let receipt = try committed(store.commitTaskCapture(request))
        XCTAssertEqual(try store.resolveTaskCapture(request.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try counts(store), [1, 2, 2, 5, 5, 1, 5])
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }

    private func makeTag(_ name: String) throws -> LibraryTag {
        try LibraryTag(reference: .init(object: .init(library: DomainExamples.scope.library, object: .fresh()), revision: .fresh()), name: name)
    }

    private func capture(_ index: Int, _ tags: [String]) throws -> LocalTaskCaptureRequest {
        try .init(reference: ref(), task: TaskAggregateExamples.snapshot(index), tagNames: tags)
    }

    private func committed(_ outcome: CommitOutcome<TaskCaptureResult>) throws -> CommitReceipt<TaskCaptureResult> {
        guard case .committed(let receipt) = outcome else {
            XCTFail("未确认原子保存: \(outcome)")
            throw TaskPersistenceError.unavailable
        }
        return receipt
    }

    private func retire(_ tag: LibraryTag, on store: TemporaryTaskStore) throws -> LibraryTag {
        let request = try LocalTagRequest(reference: ref(), mutation: .lifecycle(.init(expected: tag.reference, newRevision: .fresh(),
            isRecycled: true, effectiveAt: DomainExamples.instant(42))))
        guard case .committed(let receipt) = try store.commitTag(request) else { throw TaskPersistenceError.unavailable }
        return receipt.output.tag
    }

    private func counts(_ store: TemporaryTaskStore) throws -> [Int] {
        try store.queue.read { db in
            try ["tasks", "tags", "tag_memberships", "requests", "business_effects", "task_captures", "task_capture_children"].map { table in
                try XCTUnwrap(Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"))
            }
        }
    }

    private func awaitCommits(
        on stores: [TemporaryTaskStore], requests: [LocalTaskCaptureRequest]
    ) -> [Result<CommitOutcome<TaskCaptureResult>, Error>] {
        let attempts = CaptureAttempts()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            attempts.append(Result { try stores[index].commitTaskCapture(requests[index]) })
        }
        return attempts.read()
    }
}

private final class CaptureAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Result<CommitOutcome<TaskCaptureResult>, Error>] = []

    func append(_ result: Result<CommitOutcome<TaskCaptureResult>, Error>) {
        lock.lock()
        defer { lock.unlock() }
        values.append(result)
    }

    func read() -> [Result<CommitOutcome<TaskCaptureResult>, Error>] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

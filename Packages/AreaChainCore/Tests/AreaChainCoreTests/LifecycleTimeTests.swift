import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class LifecycleTimeTests: XCTestCase {
    func testRenameNoChangeReplayAndARejectedClockDoNotRestampTheTag() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let tag = try LibraryTag(reference: object(), name: "Original tag")
        _ = try confirmed(first.commitTag(.init(reference: request(), mutation: .create(tag))))
        let recycle = try change(tag, true, at: 20)
        let retired = try confirmed(first.commitTag(recycle))
        let renamed = try confirmed(second.commitTag(.init(reference: request(), mutation: .rename(.init(
            expected: retired.output.tag.reference, newRevision: .fresh(), name: "Different tag"))))).output.tag
        let noop = try change(renamed, true, at: 300)
        guard case .noChange = try second.commitTag(noop) else { return XCTFail("Expected unchanged tombstone") }
        let observed = try first.readTrashTarget(.object(tag.reference.object, kind: .tag))
        XCTAssertEqual(observed.recycledAt, try instant(20))
        XCTAssertEqual(observed.name, renamed.name)
        let reversed = try change(renamed, false, at: 19)
        XCTAssertEqual(try first.commitTag(reversed), .rejected(.expectedStateMismatch))
        XCTAssertNil(try second.resolveTag(reversed.reference))
        XCTAssertEqual(try second.readTrashTarget(.object(tag.reference.object, kind: .tag)), observed)
        let restored = try confirmed(first.commitTag(change(renamed, false, at: 20))).output.tag
        _ = try confirmed(second.commitTag(change(restored, true, at: 40)))
        XCTAssertEqual(try second.commitTag(recycle), .alreadyCommitted(retired))
        XCTAssertEqual(try first.readTrashTarget(.object(tag.reference.object, kind: .tag)).recycledAt, try instant(40))
    }

    func testSchemaFortyRejectsLegacyNoChangeAndAuditRejectsAReplacedTimedRequest() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let time = try instant(10)
        let current = try ManualCollectionSnapshot(reference: object(), title: "No-op", createdAt: time, modifiedAt: time, members: [])
        _ = try confirmed(store.commitCollection(.init(reference: request(), mutation: .create(current))))
        let ref = request(), next = ObjectRevision.fresh()
        let old = LocalCollectionRequest(reference: ref, mutation: .restore(.init(object: current.reference.object,
            expectedRevision: current.reference.revision, newRevision: next, modifiedAt: time)))
        XCTAssertEqual(try store.commitCollection(old), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveCollection(ref))
        let new = LocalCollectionRequest(reference: ref, mutation: .restore(.init(object: current.reference.object,
            expectedRevision: current.reference.revision, newRevision: next, modifiedAt: time, effectiveAt: time)))
        guard case .noChange = try store.commitCollection(new) else { return XCTFail("Expected timed no-op") }
        let raw = try CollectionSnapshotCoding.encode(old)
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET input=? WHERE request=?", arguments: [raw, ref.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolveCollection(ref)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testAuditedTimestampCannotDisagreeWithTheTypedOriginal() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let tag = try LibraryTag(reference: object(), name: "Stamped")
        _ = try confirmed(store.commitTag(.init(reference: request(), mutation: .create(tag))))
        let written = try change(tag, true, at: 20)
        _ = try confirmed(store.commitTag(written))
        try store.queue.write { db in
            try db.execute(sql: "UPDATE business_effects SET occurred=21 WHERE request=?", arguments: [written.reference.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolveTag(written.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testEarlierResourceEpochCannotReturnThroughAChangedCurrentPayload() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (create, initial) = try ResourceExamples.stage(store)
        _ = try confirmed(store.commitResource(create))
        let recycled = try confirmed(store.commitResource(change(initial, true, at: 20))).output
        let earlier = try confirmed(store.commitResource(change(recycled, false, at: 30))).output
        let oldRead = try store.openResourceVersion(earlier.content.reference)
        let recycledAgain = try confirmed(store.commitResource(change(earlier, true, at: 40))).output
        let later = try confirmed(store.commitResource(change(recycledAgain, false, at: 50))).output.metadata
        let wrong = try ResourceMetadata(reference: later.reference, name: later.name, notes: later.notes, createdAt: later.createdAt,
            modifiedAt: later.modifiedAt, protection: later.protection, isRecycled: later.isRecycled,
            lifecycleRevision: earlier.metadata.lifecycleRevision)
        let payload = try ResourceSnapshotCoding.encode(wrong)
        let target = later.reference.object
        try store.queue.write { db in
            try db.execute(sql: "UPDATE resources SET payload=? WHERE object=?", arguments: [payload, target.object.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.readResource(target)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.requireActiveLifecycle(ResourceLifecycleWitness(earlier.metadata)))
        XCTAssertThrowsError(try oldRead.source.read(offset: 0, maximumByteCount: 2))
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    private func change(_ tag: LibraryTag, _ recycled: Bool, at time: Double) throws -> LocalTagRequest {
        try .init(reference: request(), mutation: .lifecycle(.init(expected: tag.reference, newRevision: .fresh(),
            isRecycled: recycled, effectiveAt: instant(time))))
    }

    private func change(_ source: ResourceSnapshot, _ recycled: Bool, at time: Double) throws -> LocalResourceRequest {
        try .init(reference: request(), mutation: .setRecycled(.init(expected: source.metadata.reference, newRevision: .fresh(),
            modifiedAt: max(source.metadata.modifiedAt, instant(time)), recycled: recycled, effectiveAt: instant(time))))
    }

    private func instant(_ value: Double) throws -> Instant { try DomainExamples.instant(value) }
    private func object() -> ObjectRevisionRef { .init(object: .init(library: DomainExamples.scope.library, object: .fresh()), revision: .fresh()) }
    private func request() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func confirmed<T>(_ outcome: CommitOutcome<T>) throws -> CommitReceipt<T> {
        guard case .committed(let receipt) = outcome else { throw TaskPersistenceError.unavailable }
        return receipt
    }
}

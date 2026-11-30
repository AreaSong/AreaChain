import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class CollectionStoredResultTests: XCTestCase {
    func testFreshReadReturnsCompleteCreateReplaceNoChangeAndDeleteFactsWithoutSubmittingOrOverwritingCurrent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let first = try snapshot(title: "original", at: 10), create = request(.create(first))
        _ = try store.commitCollection(create)
        let edited = try snapshot(object: first.reference.object, title: "later edit", at: 20)
        let replace = request(.replace(edited, expectedRevision: first.reference.revision))
        _ = try store.commitCollection(replace)
        let noop = request(.replace(edited, expectedRevision: edited.reference.revision))
        _ = try store.commitCollection(noop)
        let deletion = request(.delete(.init(object: first.reference.object, expectedRevision: edited.reference.revision,
            newRevision: .fresh(), modifiedAt: try DomainExamples.instant(30), effectiveAt: try DomainExamples.instant(30))))
        _ = try store.commitCollection(deletion)
        let deleted = try XCTUnwrap(store.readCollection(first.reference.object))
        try store.close()
        let fresh = try fixture.open(); defer { try? fresh.close() }
        let before = try CandidateFileBytes(fixture.url)
        let count = try fresh.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM requests") }
        let requests = [create, replace, noop, deletion]
        let baselines: [ManualCollectionSnapshot?] = [nil, first, edited, edited]
        let outputs = [first, edited, edited, deleted]
        for index in requests.indices {
            let value = try XCTUnwrap(fresh.readCollectionResult(requests[index].reference))
            XCTAssertEqual(value.request, requests[index]); XCTAssertEqual(value.baseline, baselines[index])
            XCTAssertEqual(value.output, outputs[index]); XCTAssertEqual(value.commitID != nil, index != 2)
            XCTAssertEqual(try fresh.resolveCollection(requests[index].reference), value.outcome)
            XCTAssertEqual(try fresh.readCollection(first.reference.object), deleted)
        }
        XCTAssertTrue(deleted.isDeleted)
        XCTAssertNil(try fresh.readCollectionResult(RecordPersistenceExamples.request(DomainExamples.scope.library)))
        XCTAssertEqual(try fresh.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM requests") }, count)
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        let foreign = CommitRequestRef(library: .fresh(), invocation: .fresh(), request: .fresh())
        XCTAssertThrowsError(try fresh.readCollectionResult(foreign)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        let task = try TaskAggregateExamples.snapshot(98_001), taskRequest = TaskAggregateExamples.request(.create(task))
        _ = try fresh.commit(taskRequest)
        XCTAssertThrowsError(try fresh.readCollectionResult(taskRequest.reference)) {
            XCTAssertEqual($0 as? CollectionValidation, .requestIdentityMismatch)
        }
    }
    func testFullResultRejectsWrongScopeTargetBaselineOutputAndCommitClassification() throws {
        let first = try snapshot(title: "first", at: 10), other = try snapshot(title: "other", at: 10)
        let create = request(.create(first))
        XCTAssertThrowsError(try CollectionStoredResult(request: create, baseline: nil, output: first, commitID: nil))
        XCTAssertThrowsError(try CollectionStoredResult(request: create, baseline: other, output: first, commitID: .init(rawValue: UUID())))
        XCTAssertThrowsError(try CollectionStoredResult(request: create, baseline: nil, output: other, commitID: .init(rawValue: UUID())))
        let wrongRef = LocalCollectionRequest(reference: .init(library: .fresh(), invocation: .fresh(), request: .fresh()), mutation: create.mutation)
        XCTAssertThrowsError(try CollectionStoredResult(request: wrongRef, baseline: nil, output: first, commitID: .init(rawValue: UUID())))
        let noop = request(.replace(first, expectedRevision: first.reference.revision))
        XCTAssertThrowsError(try CollectionStoredResult(request: noop, baseline: first, output: first, commitID: .init(rawValue: UUID())))
        let valid = try CollectionStoredResult(request: create, baseline: nil, output: first, commitID: .init(rawValue: UUID()))
        XCTAssertEqual(valid.request, create); XCTAssertEqual(valid.output, first)
    }
    private func snapshot(object: ObjectRef? = nil, title: String, at time: Double) throws -> ManualCollectionSnapshot {
        try .init(reference: .init(object: object ?? .init(library: DomainExamples.scope.library, object: .fresh()), revision: .fresh()),
            title: title, createdAt: DomainExamples.instant(10), modifiedAt: DomainExamples.instant(time), members: [])
    }
    private func request(_ mutation: LocalCollectionMutation) -> LocalCollectionRequest {
        .init(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), mutation: mutation)
    }
}

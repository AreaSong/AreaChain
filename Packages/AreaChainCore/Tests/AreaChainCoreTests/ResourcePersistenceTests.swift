import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ResourcePersistenceTests: XCTestCase {
    func testStageDoesNotPublishAndSameBytesHaveIndependentObjectsAndOnePhysicalBlob() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ResourceExamples.bytesRoot(fixture).path))
        let (request, first) = try ResourceExamples.stage(store)
        XCTAssertNil(try store.readResource(first.metadata.reference.object))
        XCTAssertNil(try store.resolveResource(request.reference))
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), first)
        let (secondRequest, second) = try ResourceExamples.stage(store, index: 1)
        _ = try store.commitResource(secondRequest)
        XCTAssertNotEqual(first.metadata.reference.object, second.metadata.reference.object)
        XCTAssertEqual(first.content.digest, second.content.digest)
        let files = try FileManager.default.contentsOfDirectory(atPath: ResourceExamples.bytesRoot(fixture).path)
        XCTAssertEqual(files.filter { $0.hasPrefix("blob-") }.count, 1)
        XCTAssertEqual(try store.openResource(.current(first.metadata.reference.object)).bytes, Data("synthetic file".utf8))
        XCTAssertEqual(try store.listResources(limit: 1, after: nil).items.count, 1)
        XCTAssertNotNil(try store.listResources(limit: 1, after: nil).next)
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), first)
    }

    func testNewContentKeepsFixedVersionAndSearchOnlyOwnMetadata() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store)
        _ = try store.commitResource(request)
        let operation = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let content = try store.stageResource(.init(request: operation,
            version: .init(object: original.metadata.reference.object, contentRevision: .fresh()), filename: "new.png",
            mediaType: "image/png", data: Data("replacement bytes".utf8)))
        let metadata = try ResourceMetadata(reference: .init(object: original.metadata.reference.object, revision: .fresh()),
            name: "new name", notes: "needle own note", createdAt: original.metadata.createdAt, modifiedAt: DomainExamples.instant(20))
        let edit = LocalResourceRequest(reference: operation, mutation: .edit(.init(metadata: metadata,
            expectedRevision: original.metadata.reference.revision, content: content)))
        let changed = try ResourceExamples.output(store.commitResource(edit))
        XCTAssertEqual(try store.openResource(.fixed(original.content.reference)).bytes, Data("synthetic file".utf8))
        XCTAssertEqual(try store.openResource(.current(metadata.reference.object)).content, content)
        if case .resource(let read) = try store.readContentObject(.current(metadata.reference.object), position: .object) {
            XCTAssertEqual(read.snapshot, changed)
        } else { XCTFail("资源不能伪造成正文") }
        let search = try ContentSearchExamples.search(store)
        let hit = try XCTUnwrap(search.hit(for: metadata.reference.object))
        XCTAssertEqual(hit.locations, [.notes]); XCTAssertNil(hit.documentVersion); XCTAssertEqual(hit.resourceVersion, content.reference)
        XCTAssertEqual(try store.openSearchHit(search, object: metadata.reference.object, location: .notes).resource?.snapshot, changed)
        XCTAssertEqual(try ContentSearchExamples.search(store, "replacement bytes").knownCount, 0)
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), original)
    }

    func testRequestGlobalIdentityWrongPayloadNoChangeAndStaleCAS() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store)
        _ = try store.commitResource(request)
        let task = try TaskAggregateExamples.snapshot()
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(task), reference: request.reference)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveRecord(request.reference), .rejected(.requestIdentityMismatch))
        let different = try ResourceMetadata(reference: original.metadata.reference, name: "different", createdAt: original.metadata.createdAt,
                                            modifiedAt: original.metadata.modifiedAt)
        let wrongPayload = try ResourceSnapshot(metadata: different, content: original.content)
        XCTAssertEqual(try store.commitResource(.init(reference: request.reference, mutation: .create(wrongPayload))),
                       .rejected(.requestIdentityMismatch))
        let noChangeReference = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let proposed = try ResourceMetadata(reference: .init(object: original.metadata.reference.object, revision: .fresh()),
            name: original.metadata.name, notes: original.metadata.notes, createdAt: original.metadata.createdAt, modifiedAt: DomainExamples.instant(30))
        let noChange = LocalResourceRequest(reference: noChangeReference, mutation: .edit(.init(metadata: proposed,
            expectedRevision: original.metadata.reference.revision, content: original.content)))
        guard case .noChange(let receipt) = try store.commitResource(noChange) else { return XCTFail("必须为noChange") }
        XCTAssertEqual(receipt.output, original)
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(store.resolveResource(noChangeReference))), original)
        let stale = LocalResourceRequest(reference: RecordPersistenceExamples.request(DomainExamples.scope.library),
            mutation: .edit(.init(metadata: proposed, expectedRevision: .fresh(), content: original.content)))
        XCTAssertEqual(try store.commitResource(stale), .rejected(.expectedStateMismatch))
    }

    func testRegistrationFailureAtEachTableRollsBackButPreparedBytesCanRecover() throws {
        for table in ["objects", "resources", "resource_versions", "requests"] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let (request, snapshot) = try ResourceExamples.stage(store)
            try fixture.sql("CREATE TRIGGER resource_failure BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            XCTAssertThrowsError(try store.commitResource(request))
            XCTAssertNil(try store.readResource(snapshot.metadata.reference.object)); XCTAssertNil(try store.resolveResource(request.reference))
            XCTAssertTrue(FileManager.default.fileExists(atPath: ResourceExamples.blob(fixture, snapshot.content).path))
            try fixture.sql("DROP TRIGGER resource_failure")
            XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), snapshot)
        }
    }

    func testMissingAndDamagedBytesAreNotReadyAndDoNotBlockUnrelatedTaskOrRecord() throws {
        for missing in [true, false] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let (request, snapshot) = try ResourceExamples.stage(store); _ = try store.commitResource(request)
            let task = try ContentSearchExamples.task(store), record = try ContentSearchExamples.record(store)
            let path = ResourceExamples.blob(fixture, snapshot.content)
            if missing { try FileManager.default.removeItem(at: path) } else { try Data("corrupt bytes".utf8).write(to: path) }
            XCTAssertThrowsError(try store.openResource(.current(snapshot.metadata.reference.object))) {
                XCTAssertEqual($0 as? ResourceValidation, missing ? .missingBytes : .corruptBytes)
            }
            XCTAssertEqual(try store.readTask(task.occurrence.reference), task)
            XCTAssertEqual(try store.readRecord(record.metadata.reference.object), record)
            XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), snapshot)
        }
    }
}

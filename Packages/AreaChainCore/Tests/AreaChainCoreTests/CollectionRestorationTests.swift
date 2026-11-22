import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class CollectionRestorationTests: XCTestCase {
    func testRestorePreservesMembersAndBytesAcrossConnectionsAndRejectsOlderCandidates() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let bytes = Data("original managed resource".utf8)
        let (importRequest, asset) = try ResourceExamples.stage(first, index: 202, bytes: bytes)
        _ = try first.commitResource(importRequest)
        let resource = asset.metadata.reference.object
        let original = try snapshot(members: [
            .init(id: .fresh(), target: .resource(.current(resource))),
            .init(id: .fresh(), target: .resource(.fixed(asset.content.reference)))
        ])
        let create = request(.create(original))
        _ = try first.commitCollection(create)
        let deletion = try request(.delete(change(original, time: 20)))
        let tombstone = try output(first.commitCollection(deletion))
        XCTAssertEqual(try first.listRecycledCollections(limit: 1).items, [tombstone])
        XCTAssertEqual(try first.readCollectionRestoreTarget(.name(original.title)), tombstone)
        let restoration = try request(.restore(change(tombstone, time: 30)))
        let current = try output(second.commitCollection(restoration))
        XCTAssertTrue(try first.verifiesCollectionRestoration(from: tombstone, to: current))
        XCTAssertFalse(try first.verifiesCollectionRestoration(from: tombstone, to: original))
        XCTAssertEqual(current.reference.object, original.reference.object)
        XCTAssertEqual(current.createdAt, original.createdAt)
        XCTAssertEqual(current.members, original.members)
        XCTAssertFalse(current.isDeleted)
        XCTAssertEqual(try first.openResource(.fixed(asset.content.reference)).bytes, bytes)
        XCTAssertEqual(try first.readResource(resource), asset)
        XCTAssertEqual(try first.listRecycledCollections(limit: 1).items, [])
        let active = try request(.restore(change(current, time: 40)))
        guard case .noChange(let receipt) = try second.commitCollection(active) else { return XCTFail("same revision must remain unchanged") }
        XCTAssertEqual(receipt.output, current)
        XCTAssertEqual(try second.commitCollection(request(restoration.mutation)), .rejected(.expectedStateMismatch))
        let renamed = try snapshot(reference: .init(object: current.reference.object, revision: .fresh()),
            title: "Later name", members: current.members, modified: 50)
        _ = try second.commitCollection(request(.replace(renamed, expectedRevision: current.reference.revision)))
        XCTAssertTrue(try first.verifiesCollectionRestoration(from: tombstone, to: renamed))
        XCTAssertFalse(try first.verifiesCollectionRestoration(from: tombstone, to: current))
        _ = try second.commitCollection(request(.delete(change(renamed, time: 60))))
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let response = try reopened.commitCollection(restoration)
        guard case .alreadyCommitted(let restoredReceipt) = response else { return XCTFail("original result must replay") }
        XCTAssertEqual(restoredReceipt.output, current)
        XCTAssertEqual(try output(reopened.commitCollection(deletion)), tombstone)
        XCTAssertEqual(try output(reopened.commitCollection(create)), original)
        XCTAssertEqual(try reopened.readCollection(original.reference.object)?.isDeleted, true)
        XCTAssertEqual(try reopened.readResource(resource), asset)
    }

    func testRecycledLookupUsesLiteralTitleUniquenessAndSeparateCursor() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let first = try snapshot(title: "same"), second = try snapshot(title: "same"), active = try snapshot(title: "same")
        for item in [first, second, active] { _ = try store.commitCollection(request(.create(item))) }
        for item in [first, second] { _ = try store.commitCollection(request(.delete(change(item, time: 20)))) }
        XCTAssertThrowsError(try store.readCollectionRestoreTarget(.name("same"))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName)
        }
        XCTAssertEqual(try store.readCollectionTarget(.name("same")), active)
        let page1 = try store.listRecycledCollections(limit: 1)
        let after = try XCTUnwrap(page1.next)
        let page2 = try store.listRecycledCollections(limit: 1, after: after)
        XCTAssertEqual(Set((page1.items + page2.items).map(\.reference.object)), Set([first.reference.object, second.reference.object]))
        XCTAssertNil(page2.next)
        XCTAssertEqual(try store.readCollectionRestoreTarget(.reference(active.reference.object)), active)
    }

    func testRestoreKeepsUnavailableFixedBytesAsMetadataAndMakesCollectionSearchable() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (importRequest, asset) = try ResourceExamples.stage(store, index: 203, bytes: Data("removed from synthetic byte store".utf8))
        _ = try store.commitResource(importRequest)
        let target = CollectionMemberTarget.resource(.fixed(asset.content.reference))
        let original = try snapshot(title: "Find restored collection", members: [.init(id: .fresh(), target: target)])
        _ = try store.commitCollection(request(.create(original)))
        let tombstone = try output(store.commitCollection(request(.delete(change(original, time: 20)))))
        let query = ContentSearchQuery(library: DomainExamples.scope.library, text: "Find restored collection")
        let hidden = try store.search(.init(query: query), cancellation: .init())
        XCTAssertNil(hidden.hit(for: original.reference.object))
        try FileManager.default.removeItem(at: ResourceExamples.blob(fixture, asset.content))
        let restored = try output(store.commitCollection(request(.restore(change(tombstone, time: 30)))))
        XCTAssertEqual(restored.members, original.members)
        XCTAssertEqual(try store.readResource(asset.metadata.reference.object), asset)
        XCTAssertThrowsError(try store.openResource(target.reference))
        let displayed = try store.search(.init(query: query), cancellation: .init())
        XCTAssertEqual(displayed.hit(for: original.reference.object)?.kind, .collection)
    }

    func testLegacyCollectionRequestEncodingRetainsTheOriginalCanonicalShape() throws {
        let snapshot = try snapshot(), object = snapshot.reference.object
        let change = try change(snapshot, time: 20)
        let ref = RecordPersistenceExamples.request(object.library)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: CollectionSnapshotCoding.encode(snapshot)) as? [String: Any])
        let deleted: [String: Any] = ["_0": object.library.rawValue.uuidString, "_1": object.object.rawValue.uuidString,
            "_2": change.expectedRevision.rawValue.uuidString, "_3": change.newRevision.rawValue.uuidString,
            "_4": change.modifiedAt.value.timeIntervalSinceReferenceDate]
        let examples: [(LocalCollectionMutation, [String: Any])] = [
            (.create(snapshot), ["create": ["_0": payload]]),
            (.replace(snapshot, expectedRevision: change.expectedRevision),
             ["replace": ["_0": payload, "_1": change.expectedRevision.rawValue.uuidString]]),
            (.delete(change), ["delete": deleted]),
        ]
        for (mutation, legacyPayload) in examples {
            let legacy: [String: Any] = ["format": 1, "library": ref.library.rawValue.uuidString,
                "invocation": ref.invocation.rawValue.uuidString, "request": ref.request.rawValue.uuidString, "mutation": legacyPayload]
            let bytes = try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys, .withoutEscapingSlashes])
            let request = LocalCollectionRequest(reference: ref, mutation: mutation)
            XCTAssertEqual(try CollectionSnapshotCoding.encode(request), bytes)
            XCTAssertEqual(try CollectionSnapshotCoding.request(from: bytes), request)
        }
    }

    func testLineageRejectsMissingForkedCyclicAndUnchangedEvidence() throws {
        let original = try snapshot()
        let create = try stored(.create(original), from: nil)
        let deletion = try stored(.delete(change(original, time: 20)), from: original)
        let tombstone = deletion.output
        let restore = try stored(.restore(change(tombstone, time: 30)), from: tombstone)
        let head = restore.output
        let noop = try stored(.restore(change(head, time: 31)), from: head)
        let fork = try stored(.restore(change(tombstone, time: 40)), from: tombstone)
        XCTAssertTrue(CollectionRestorationLineage.proves(from: tombstone, to: head, history: [restore, create, deletion]))
        for bad in [[deletion, restore], [create, deletion, restore, fork], [create, deletion, noop]] {
            XCTAssertFalse(CollectionRestorationLineage.proves(from: tombstone, to: head, history: bad))
        }
        let a = try snapshot(reference: head.reference, title: "A", modified: 50)
        let b = try snapshot(reference: .init(object: head.reference.object, revision: .fresh()), title: "B", modified: 50)
        let cycle = try [stored(.replace(a, expectedRevision: b.reference.revision), from: b),
                         stored(.replace(b, expectedRevision: a.reference.revision), from: a)]
        XCTAssertFalse(CollectionRestorationLineage.proves(from: tombstone, to: a, history: cycle))
    }

    func testSchemaSixteenWithExistingCollectionAndJournalRejectsWithoutWriting() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? legacy.close() }
        try legacy.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_autocheckpoint=0") }
        let original = try snapshot(), ref = original.reference, library = ref.object.library.rawValue.uuidString
        let entry = try stored(.create(original), from: nil)
        try legacy.write { db in
            // 17 只增加请求变体，DDL 除原格式标记外仍是 16。
            let oldScope = "CREATE TABLE store_scope (library TEXT PRIMARY KEY NOT NULL, format INTEGER NOT NULL CHECK(format = 16))"
            for sql in [oldScope] + TaskStoreSchema.statements.dropFirst() { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=16")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,16)", arguments: [library])
            let revision = ObjectRevision.fresh().rawValue.uuidString
            try db.execute(sql: "INSERT INTO task_parent_state(library,initial_revision,revision) VALUES (?,?,?)",
                arguments: [library, revision, revision])
            let object = ref.object.object.rawValue.uuidString
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'collection')", arguments: [library, object])
            try db.execute(sql: "INSERT INTO collections(library,object,revision,deleted,payload) VALUES (?,?,?,0,?)",
                arguments: [library, object, ref.revision.rawValue.uuidString, try CollectionSnapshotCoding.encode(original)])
            try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'collection',?,NULL,?,?)",
                arguments: [library, entry.request.reference.invocation.rawValue.uuidString, entry.request.reference.request.rawValue.uuidString,
                    try CollectionSnapshotCoding.encode(entry.request), try CollectionSnapshotCoding.encode(original), entry.commitID?.rawValue.uuidString])
        }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        XCTAssertEqual(try legacy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }, 16)
        XCTAssertEqual(try legacy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM collections") }, 1)
    }

    private func snapshot(reference: ObjectRevisionRef? = nil, title: String = "Restoration", members: [CollectionMember] = [],
                          modified: Double = 10) throws -> ManualCollectionSnapshot {
        try .init(reference: reference ?? .init(object: .init(library: DomainExamples.scope.library, object: .fresh()), revision: .fresh()),
            title: title, createdAt: DomainExamples.instant(10), modifiedAt: DomainExamples.instant(modified), members: members)
    }

    private func change(_ item: ManualCollectionSnapshot, time: Double) throws -> CollectionDeletion {
        try .init(object: item.reference.object, expectedRevision: item.reference.revision, newRevision: .fresh(), modifiedAt: DomainExamples.instant(time))
    }

    private func request(_ mutation: LocalCollectionMutation) -> LocalCollectionRequest {
        .init(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), mutation: mutation)
    }

    private func stored(_ mutation: LocalCollectionMutation, from baseline: ManualCollectionSnapshot?) throws -> CollectionStoredResult {
        let change = try CollectionPreparation.apply(mutation, current: baseline)
        return try .init(request: request(mutation), baseline: baseline, output: change.snapshot,
            commitID: change.changed ? .init(rawValue: UUID()) : nil)
    }

    private func output(_ result: CommitOutcome<ManualCollectionSnapshot>) throws -> ManualCollectionSnapshot {
        if case .committed(let receipt) = result { return receipt.output }
        if case .alreadyCommitted(let receipt) = result { return receipt.output }
        throw TaskPersistenceError.unavailable
    }
}

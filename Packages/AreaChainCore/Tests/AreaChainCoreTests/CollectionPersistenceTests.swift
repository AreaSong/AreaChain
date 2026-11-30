import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class CollectionPersistenceTests: XCTestCase {
    func testLiteralLookupEqualityAndReadingKeepCanonicalEquivalentNamesAsSeparateObjects() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let first = try value(title: "caf\u{e9}"), second = try value(title: "cafe\u{301}")
        _ = try store.commitCollection(request(.create(first))); _ = try store.commitCollection(request(.create(second)))
        XCTAssertNotEqual(CollectionTargetLookup.name(first.title), .name(second.title))
        XCTAssertEqual(CollectionTargetLookup.reference(first.reference.object), .reference(first.reference.object))
        XCTAssertNotEqual(CollectionTargetLookup.name(first.reference.object.object.rawValue.uuidString), .reference(first.reference.object))
        XCTAssertEqual(try store.readCollectionTarget(.name(first.title)).reference, first.reference)
        XCTAssertEqual(try store.readCollectionTarget(.name(second.title)).reference, second.reference)
    }
    func testMixedMembersUseOriginalObjectsKeepOrderAndVersionsThroughReplayEditDeleteAndReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let task = try TaskAggregateExamples.snapshot(96_001), record = try RecordPersistenceExamples.snapshot(101, title: "Original record")
        _ = try store.commit(TaskAggregateExamples.request(.create(task)))
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(record)))
        let (resourceRequest, resource) = try ResourceExamples.stage(store, index: 101, bytes: Data("version one".utf8))
        _ = try store.commitResource(resourceRequest)
        let secondRef = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let nextContent = try store.stageResource(.init(request: secondRef,
            version: .init(object: resource.metadata.reference.object, contentRevision: .fresh()),
            filename: "second.txt", mediaType: "text/plain", data: Data("version two".utf8)))
        let now = try DomainExamples.instant(20)
        let nextMetadata = try ResourceMetadata(reference: .init(object: resource.metadata.reference.object, revision: .fresh()),
            name: resource.metadata.name, createdAt: resource.metadata.createdAt, modifiedAt: now)
        _ = try store.commitResource(.init(reference: secondRef, mutation: .edit(.init(metadata: nextMetadata,
            expectedRevision: resource.metadata.reference.revision, content: nextContent))))
        let targets: [CollectionMemberTarget] = [.task(task.definition.reference.object), .record(record.metadata.reference.object),
            .resource(.current(resource.metadata.reference.object)), .resource(.fixed(resource.content.reference)), .resource(.fixed(nextContent.reference))]
        let collection = try value(targets: targets), create = request(.create(collection))
        XCTAssertEqual(try output(store.commitCollection(create)), collection)
        XCTAssertEqual(try output(XCTUnwrap(store.resolveCollection(create.reference))), collection)
        let noChange = try ManualCollectionSnapshot(reference: .init(object: collection.reference.object, revision: .fresh()),
            title: collection.title, createdAt: collection.createdAt, modifiedAt: now, members: collection.members)
        guard case .noChange = try store.commitCollection(request(.replace(noChange, expectedRevision: collection.reference.revision))) else {
            return XCTFail("相同成员与标题必须明确noChange")
        }
        let edit = try RecordPersistenceExamples.edit(record, title: record.metadata.title,
            edits: [.replaceText(record.document.blocks[0].id, "edited original 中文")])
        let edited = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(edit))))
        XCTAssertEqual(try store.readCollection(collection.reference.object)?.members, collection.members)
        XCTAssertEqual(try store.readObjectDocument(record.metadata.reference.object)?.document, edited.document)
        XCTAssertEqual(try store.openResource(.current(resource.metadata.reference.object)).bytes, Data("version two".utf8))
        XCTAssertEqual(try store.openResource(.fixed(resource.content.reference)).bytes, Data("version one".utf8))
        let query = ContentSearchQuery(library: DomainExamples.scope.library, text: "Manual collection")
        let found = try store.search(.init(query: query), cancellation: .init())
        let hit = try XCTUnwrap(found.hit(for: collection.reference.object))
        XCTAssertEqual(hit.kind, .collection)
        XCTAssertNil(try store.openSearchHit(found, object: collection.reference.object, location: .title).location)
        let deletion = request(.delete(.init(object: collection.reference.object, expectedRevision: collection.reference.revision,
            newRevision: .fresh(), modifiedAt: try DomainExamples.instant(30), effectiveAt: try DomainExamples.instant(30))))
        let tombstone = try output(store.commitCollection(deletion))
        XCTAssertTrue(tombstone.isDeleted); XCTAssertEqual(tombstone.members, collection.members)
        XCTAssertTrue(try store.listCollections(limit: 10).items.isEmpty)
        XCTAssertEqual(try output(store.commitCollection(create)), collection)
        XCTAssertEqual(try store.readCollection(collection.reference.object), tombstone)
        XCTAssertEqual(try store.readRecord(record.metadata.reference.object), edited)
        XCTAssertEqual(try store.readObjectDocument(task.definition.reference.object)?.document, task.document)
        XCTAssertEqual(try store.openResource(.fixed(resource.content.reference)).bytes, Data("version one".utf8))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readCollection(collection.reference.object), tombstone)
        XCTAssertEqual(try output(XCTUnwrap(reopened.resolveCollection(create.reference))), collection)
        XCTAssertEqual(try reopened.readRecord(record.metadata.reference.object), edited)
        XCTAssertEqual(try reopened.openResource(.current(resource.metadata.reference.object)).bytes, Data("version two".utf8))
        XCTAssertTrue(try reopened.search(.init(query: query), cancellation: .init()).page(query: query, limit: 10).items.isEmpty)
    }
    func testDuplicateTargetsWrongKindAndAllCurrentRequestNamespacesAreRejectedWithoutPoisoning() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let task = try TaskAggregateExamples.snapshot(96_002)
        let taskRequest = TaskAggregateExamples.request(.create(task)); _ = try store.commit(taskRequest)
        let member = CollectionMember(id: .fresh(), target: .task(task.definition.reference.object))
        XCTAssertThrowsError(try value(members: [member, .init(id: .fresh(), target: member.target)])) {
            XCTAssertEqual($0 as? CollectionValidation, .duplicateTarget)
        }
        let collection = try value(members: [member]), create = request(.create(collection))
        XCTAssertEqual(try store.commitCollection(.init(reference: taskRequest.reference, mutation: create.mutation)), .rejected(.requestIdentityMismatch))
        _ = try store.commitCollection(create)
        XCTAssertEqual(try store.resolveRecord(create.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolve(create.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveResource(create.reference), .rejected(.requestIdentityMismatch))
        let raw = try RecordPersistenceExamples.snapshot(102)
        XCTAssertEqual(try store.commitRecord(.init(reference: create.reference, mutation: .create(raw))), .rejected(.requestIdentityMismatch))
        XCTAssertThrowsError(try store.stageResource(.init(request: RecordPersistenceExamples.request(DomainExamples.scope.library),
            version: .init(object: collection.reference.object, contentRevision: .fresh()), filename: "wrong.txt", mediaType: "text/plain", data: Data([1]))))
        let wrong = try value(targets: [.record(task.definition.reference.object)])
        XCTAssertEqual(try store.commitCollection(request(.create(wrong))), .rejected(.invalidInput))
        XCTAssertEqual(try store.readCollection(collection.reference.object), collection)
    }
    func testPublishedRevisionCannotBeReusedForAnEditOrDeletionAfterReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let first = try value(), create = request(.create(first))
        XCTAssertEqual(try output(store.commitCollection(create)), first)
        let second = try ManualCollectionSnapshot(reference: .init(object: first.reference.object, revision: .fresh()),
            title: "Second revision", createdAt: first.createdAt, modifiedAt: DomainExamples.instant(20), members: [])
        let edit = request(.replace(second, expectedRevision: first.reference.revision))
        XCTAssertEqual(try output(store.commitCollection(edit)), second)
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let reused = try ManualCollectionSnapshot(reference: first.reference, title: "Reused revision",
            createdAt: first.createdAt, modifiedAt: DomainExamples.instant(30), members: [])
        let replace = request(.replace(reused, expectedRevision: second.reference.revision))
        let delete = request(.delete(.init(object: first.reference.object, expectedRevision: second.reference.revision,
            newRevision: first.reference.revision, modifiedAt: reused.modifiedAt, effectiveAt: reused.modifiedAt)))
        for invalid in [replace, delete] {
            XCTAssertEqual(try reopened.commitCollection(invalid), .rejected(.invalidInput))
            XCTAssertNil(try reopened.readCollectionResult(invalid.reference))
        }
        let stale = request(.replace(reused, expectedRevision: first.reference.revision))
        XCTAssertEqual(try reopened.commitCollection(stale), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try reopened.readCollection(first.reference.object), second)
        XCTAssertEqual(try output(reopened.commitCollection(create)), first)
        XCTAssertEqual(try output(reopened.commitCollection(edit)), second)
    }
    func testDuplicatePublishedRevisionInLedgerIsRejectedEvenWithValidSeparateReceipts() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let first = try value()
        _ = try store.commitCollection(request(.create(first)))
        let second = try ManualCollectionSnapshot(reference: .init(object: first.reference.object, revision: .fresh()),
            title: "Second revision", createdAt: first.createdAt, modifiedAt: DomainExamples.instant(20), members: [])
        _ = try store.commitCollection(request(.replace(second, expectedRevision: first.reference.revision)))
        let reused = try ManualCollectionSnapshot(reference: first.reference, title: "Corrupted history",
            createdAt: first.createdAt, modifiedAt: DomainExamples.instant(30), members: [])
        let fake = request(.replace(reused, expectedRevision: second.reference.revision))
        let change = try CollectionPreparation.apply(fake.mutation, current: second)
        let row = try CollectionRequestRecord(request: fake, baseline: second, change: change)
        try store.queue.write { try row.insert(in: $0) }
        try assertCorrupt(fixture, store: store, object: first.reference.object, ref: fake.reference)
    }
    func testCanonicalPayloadAndOrderedMemberIndexMustAgreeOnEveryReadAndReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let task = try TaskAggregateExamples.snapshot(96_003)
        _ = try store.commit(TaskAggregateExamples.request(.create(task)))
        let collection = try value(targets: [.task(task.definition.reference.object)])
        _ = try store.commitCollection(request(.create(collection)))
        try store.queue.write { try $0.execute(sql: "UPDATE collection_members SET ordinal=7") }
        XCTAssertThrowsError(try store.readCollection(collection.reference.object)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        try store.close(); let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
    }
    func testRemovedMembersCannotHideForgedCanonicalHistoricalTargets() throws {
        for mode in 0..<3 {
            let fixture = try TaskStoreExamples(), store = try fixture.open()
            let task = try TaskAggregateExamples.snapshot(96_010)
            _ = try store.commit(TaskAggregateExamples.request(.create(task)))
            let (resourceRequest, resource) = try ResourceExamples.stage(store, index: 110)
            _ = try store.commitResource(resourceRequest)
            let original = try value(targets: [.task(task.definition.reference.object)]), create = request(.create(original))
            _ = try store.commitCollection(create)
            let empty = try ManualCollectionSnapshot(reference: .init(object: original.reference.object, revision: .fresh()),
                title: original.title, createdAt: original.createdAt, modifiedAt: DomainExamples.instant(20), members: [])
            _ = try store.commitCollection(request(.replace(empty, expectedRevision: original.reference.revision)))
            let invalid: CollectionMemberTarget
            switch mode {
            case 0: invalid = .task(.init(library: DomainExamples.scope.library, object: .fresh()))
            case 1: invalid = .record(task.definition.reference.object)
            default: invalid = .resource(.fixed(.init(object: resource.metadata.reference.object, contentRevision: .fresh())))
            }
            let forged = try ManualCollectionSnapshot(reference: original.reference, title: original.title,
                createdAt: original.createdAt, modifiedAt: original.modifiedAt,
                members: [.init(id: original.members[0].id, target: invalid)])
            let fake = LocalCollectionRequest(reference: create.reference, mutation: .create(forged))
            try store.queue.write { db in
                try db.execute(sql: "UPDATE requests SET input=?,output=? WHERE request=?",
                    arguments: [try CollectionSnapshotCoding.encode(fake), try CollectionSnapshotCoding.encode(forged),
                                create.reference.request.rawValue.uuidString])
            }
            try assertCorrupt(fixture, store: store, object: original.reference.object, ref: create.reference)
        }
    }
    func testDeletedBaselineCannotAuthorizeNoChangeForAnotherCollectionObject() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let first = try value(), second = try value()
        _ = try store.commitCollection(request(.create(first))); _ = try store.commitCollection(request(.create(second)))
        let deleted = try output(store.commitCollection(request(.delete(.init(object: second.reference.object,
            expectedRevision: second.reference.revision, newRevision: .fresh(), modifiedAt: DomainExamples.instant(20),
                effectiveAt: DomainExamples.instant(20))))))
        let fake = request(.delete(.init(object: first.reference.object, expectedRevision: deleted.reference.revision,
            newRevision: .fresh(), modifiedAt: try DomainExamples.instant(30), effectiveAt: try DomainExamples.instant(30))))
        XCTAssertThrowsError(try CollectionPreparation.apply(fake.mutation, current: deleted)) {
            XCTAssertEqual($0 as? CollectionValidation, .invalidMutation)
        }
        try store.queue.write { db in
            try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'collection',?,?,?,NULL)",
                arguments: [fake.reference.library.rawValue.uuidString, fake.reference.invocation.rawValue.uuidString,
                    fake.reference.request.rawValue.uuidString, try CollectionSnapshotCoding.encode(fake),
                    try CollectionSnapshotCoding.encode(deleted), try CollectionSnapshotCoding.encode(deleted)])
        }
        try assertCorrupt(fixture, store: store, object: first.reference.object, ref: fake.reference)
    }
    private func assertCorrupt(_ fixture: TaskStoreExamples, store: TemporaryTaskStore, object: ObjectRef, ref: CommitRequestRef) throws {
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try store.readCollection(object)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.resolveCollection(ref)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        try store.close(); let closed = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), closed)
    }
    func testUnexpectedCanonicalRequestAndCurrentReplacementInsideWriteRollsBackInsteadOfIssuingFalseReceipt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try value(), create = request(.create(original))
        let injected = try ManualCollectionSnapshot(reference: .init(object: original.reference.object, revision: .fresh()),
            title: "injected alternate", createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: [])
        let fake = LocalCollectionRequest(reference: create.reference, mutation: .create(injected))
        let input = try CollectionSnapshotCoding.encode(fake).map { String(format: "%02x", $0) }.joined()
        let output = try CollectionSnapshotCoding.encode(injected).map { String(format: "%02x", $0) }.joined()
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER replace_collection_write AFTER INSERT ON requests
                WHEN NEW.request='\(create.reference.request.rawValue.uuidString)' BEGIN
                  UPDATE collections SET revision='\(injected.reference.revision.rawValue.uuidString)',payload=X'\(output)'
                    WHERE object='\(original.reference.object.object.rawValue.uuidString)';
                  UPDATE requests SET input=X'\(input)',output=X'\(output)' WHERE request=NEW.request;
                END
                """)
        }
        XCTAssertThrowsError(try store.commitCollection(create)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertNil(try store.readCollection(original.reference.object))
        XCTAssertNil(try store.resolveCollection(create.reference))
    }
    private func value(targets: [CollectionMemberTarget] = [], members: [CollectionMember]? = nil,
                       title: String = "Manual collection") throws -> ManualCollectionSnapshot {
        let at = try DomainExamples.instant(10)
        return try .init(reference: .init(object: .init(library: DomainExamples.scope.library, object: .fresh()), revision: .fresh()),
            title: title, createdAt: at, modifiedAt: at,
            members: members ?? targets.map { .init(id: .fresh(), target: $0) })
    }
    private func request(_ mutation: LocalCollectionMutation) -> LocalCollectionRequest {
        .init(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), mutation: mutation)
    }
    private func output(_ outcome: CommitOutcome<ManualCollectionSnapshot>) throws -> ManualCollectionSnapshot {
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): receipt.output
        case .noChange(let receipt): receipt.output
        default: throw TaskPersistenceError.unavailable
        }
    }
}

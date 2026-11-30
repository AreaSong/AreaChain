import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class BookmarkOfflinePersistenceTests: XCTestCase {
    func testPreparedImagesPublishTogetherAndKeepOlderVersionsAndSourceMetadataAfterReopen() throws {
        let location = try TaskStoreExamples(), store = try location.open()
        let original = try createBookmark(store)
        let first = try prepared(store, original, body: "Offline first", time: 200, withImage: true)
        XCTAssertEqual(try store.readBusinessHistory().events.map(\.kind), [.bookmark])
        XCTAssertEqual(try store.readBookmarkOfflineJournal(first.intent.request), .prepared(first))
        XCTAssertNil(try store.readBookmarkOffline(first.snapshot.version))
        let child = try XCTUnwrap(first.assets.first)
        XCTAssertEqual(try store.commitResource(child), .rejected(.requestIdentityMismatch))
        let initial = try commit(store, first)
        let image = try XCTUnwrap(initial.document.relations.first?.target)
        XCTAssertNotNil(try store.openResource(image).bytes)
        let later = try prepared(store, original, body: "Offline second", time: 150, withImage: false)
        _ = try commit(store, later)
        let history = try store.readBusinessHistory()
        XCTAssertEqual(history.events.map(\.kind), [.bookmarkOffline, .bookmarkOffline, .bookmark])
        XCTAssertEqual(history.events.prefix(2).compactMap(\.request), [later.intent.request, first.intent.request])
        let page = try store.listBookmarkOffline(original.reference.object, limit: 1, after: nil)
        XCTAssertEqual(page.versions, [later.snapshot])
        XCTAssertEqual(try store.listBookmarkOffline(original.reference.object, limit: 1, after: page.next).versions, [initial])
        XCTAssertEqual(try store.readBookmark(original.reference.object), original)

        try store.close()
        let reopened = try location.open()
        defer { try? reopened.close() }
        let replay = try reopened.publishBookmarkOffline(first.intent.request)
        guard case .alreadyCommitted(let receipt) = replay else { return XCTFail("Expected the original outcome") }
        XCTAssertEqual(receipt.output, initial)
        XCTAssertEqual(try reopened.readBusinessHistory(), history)
        XCTAssertEqual(try reopened.requestForBookmarkOfflineVersion(initial.version), first.intent.request)
        XCTAssertEqual(try reopened.requestForBookmarkOfflineVersion(later.snapshot.version), later.intent.request)
        XCTAssertEqual(try reopened.readContentObject(.fixed(initial.version), position: .object), .bookmarkOffline(initial))
        XCTAssertNotNil(try reopened.openResource(image).bytes)
        let query = ContentSearchQuery(library: original.reference.object.library, text: "second", localeIdentifier: "en")
        let result = try reopened.search(.init(query: query), cancellation: .init())
        let hitLocation = try XCTUnwrap(result.hit(for: original.reference.object)?.locations.first)
        XCTAssertEqual(try reopened.openSearchHit(result, object: original.reference.object, location: hitLocation).bookmarkOffline, later.snapshot)
    }

    func testChangedBookmarkRejectsPublicationWithoutPublishingAssetsAndKeepsOriginalRequest() throws {
        let location = try TaskStoreExamples(), first = try location.open(), other = try location.open()
        defer { try? first.close(); try? other.close() }
        let original = try createBookmark(first)
        let archive = try prepared(first, original, body: "Original URL text", time: 100, withImage: true)
        let changed = try BookmarkSnapshot(reference: .init(object: original.reference.object, revision: .fresh()),
            url: "https://example.test/changed", title: original.title, notes: original.notes,
            createdAt: original.createdAt, modifiedAt: DomainExamples.instant(110))
        _ = try other.commitBookmark(.init(reference: ref(), mutation: .replace(changed, expected: original.reference.revision)))
        XCTAssertEqual(try first.publishBookmarkOffline(archive.intent.request), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.readBookmarkOfflineJournal(archive.intent.request), .prepared(archive))
        XCTAssertNil(try first.readBookmarkOffline(archive.snapshot.version))
        XCTAssertNil(try first.readResource(XCTUnwrap(archive.assets.first).mutation.target))
        XCTAssertEqual(try first.readBookmark(changed.reference.object), changed)
    }

    func testPublishedJournalWithMissingVersionIsCorruptAndUnpreparedCannotPublish() throws {
        let location = try TaskStoreExamples(), store = try location.open()
        defer { try? store.close() }
        let bookmark = try createBookmark(store)
        let unfinished = try intent(bookmark)
        XCTAssertEqual(try store.beginBookmarkOffline(unfinished), .awaitingContent(unfinished))
        XCTAssertEqual(try store.publishBookmarkOffline(unfinished.request), .rejected(.invalidInput))
        let archive = try prepared(store, bookmark, body: "Readable", time: 100, withImage: false)
        _ = try commit(store, archive)
        try store.queue.write { try $0.execute(sql: "DELETE FROM bookmark_offline_versions") }
        XCTAssertThrowsError(try store.readBookmarkOfflineJournal(archive.intent.request)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testPreparedOfflineAssetRejectsIndependentRecordCreationOnTheAuditedWriter() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let bookmark = try createBookmark(store)
        let archive = try prepared(store, bookmark, body: "Prepared body", time: 200, withImage: true)
        let safe = try RecordPersistenceExamples.snapshot(88)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(safe)))
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        let asset = try XCTUnwrap(archive.assets.first)
        let object = asset.mutation.target
        let document = try ContentDocument(owner: .init(object: object, kind: .record), revision: .fresh(),
            blocks: [DocumentExamples.paragraph(0, "Independent record")])
        let record = try RecordAggregateSnapshot(metadata: RecordPersistenceExamples.metadata(object), document: document)
        let rival = LocalRecordRequest(reference: ref(), mutation: .create(record))
        let counts = store.recordWriteAuditCounts
        XCTAssertNotEqual(rival.reference, asset.reference)
        XCTAssertThrowsError(try store.commitRecord(rival)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(store.recordWriteAuditCounts.full, counts.full + 1)
        XCTAssertEqual(store.recordWriteAuditCounts.reusedBefore, counts.reusedBefore)
        XCTAssertEqual(store.recordWriteAuditCounts.verifiedAfter, counts.verifiedAfter)
        XCTAssertNil(try store.resolveRecord(rival.reference))
        XCTAssertNil(try store.readRecord(object))
        XCTAssertEqual(try store.readBookmarkOfflineJournal(archive.intent.request), .prepared(archive))
        let firstTask = try TaskAggregateExamples.snapshot(89)
        _ = try store.commit(TaskAggregateExamples.request(.create(firstTask)))
        XCTAssertTrue(store.auditSnapshot.hasTaskCreationStamp)
        let definition = try DomainExamples.definition(object: object)
        let occurrence = try DomainExamples.occurrence(object: object)
        let description = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let task = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: description)
        let rivalTask = TaskAggregateExamples.request(.create(task))
        XCTAssertNotEqual(rivalTask.reference, asset.reference)
        let audit = store.taskCreationAuditCounts
        XCTAssertThrowsError(try store.commit(rivalTask)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(store.taskCreationAuditCounts.full, audit.full + 1)
        XCTAssertEqual(store.taskCreationAuditCounts.reusedBefore, audit.reusedBefore)
        XCTAssertNil(try store.resolve(rivalTask.reference))
        XCTAssertNil(try store.readDefinition(object))
        XCTAssertEqual(try commit(store, archive), archive.snapshot)
    }

    func testOfflineAssetReceiptCannotBecomeAnIndependentResourceEffect() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let bookmark = try createBookmark(store)
        let archive = try prepared(store, bookmark, body: "Offline asset evidence", time: 200, withImage: true)
        let child = try XCTUnwrap(archive.assets.first)
        _ = try commit(store, archive)
        XCTAssertNotNil(try store.resolveResource(child.reference))
        XCTAssertEqual(try store.readBusinessHistory().events.map(\.kind), [.bookmarkOffline, .bookmark])

        try store.queue.read { db in
            var resourceReads = 0
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT * FROM requests WHERE library = ?") { resourceReads += 1 }
            }
            defer { db.trace(nil) }
            let full = try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope).snapshot
            XCTAssertEqual(resourceReads, 1)
            XCTAssertEqual(try BusinessEffectLedger.project(db, scope: DomainExamples.scope).snapshot, full)
            XCTAssertEqual(resourceReads, 1)
        }

        try fixture.sql("""
            INSERT INTO business_effects(library,kind,invocation,request,commit_id)
            SELECT library,'resource',invocation,request,commit_id FROM requests WHERE kind='resource';
            UPDATE store_scope SET business_head=business_head+1;
            """)
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    private func createBookmark(_ store: TemporaryTaskStore) throws -> BookmarkSnapshot {
        let time = try DomainExamples.instant(100)
        let bookmark = try BookmarkSnapshot(reference: .init(object: DomainExamples.numberedObject(7), revision: .fresh()),
            url: "https://example.test/article", title: "Manual title", notes: "Manual notes", createdAt: time, modifiedAt: time)
        guard case .committed = try store.commitBookmark(.init(reference: ref(), mutation: .create(bookmark))) else {
            throw BookmarkOfflineError.invalidRequest
        }
        return bookmark
    }

    private func intent(_ bookmark: BookmarkSnapshot) throws -> BookmarkOfflineIntent {
        try .init(request: ref(), source: bookmark, version: .init(object: bookmark.reference.object, contentRevision: .fresh()))
    }

    private func prepared(_ store: TemporaryTaskStore, _ bookmark: BookmarkSnapshot, body: String, time: Int,
                          withImage: Bool) throws -> BookmarkOfflinePreparation {
        let intent = try intent(bookmark), now = try DomainExamples.instant(Double(time)), final = "https://example.test/final#anchor"
        XCTAssertEqual(try store.beginBookmarkOffline(intent), .awaitingContent(intent))
        var blocks = [try ContentBlock(id: .fresh(), content: .paragraph(body))]
        var images: [BookmarkOfflineImage] = [], assets: [LocalResourceRequest] = []
        if withImage {
            let request = ref(), reference = ContentVersionRef(object: DomainExamples.numberedObject(50), contentRevision: .fresh())
            let content = try store.stageResource(.init(request: request, version: reference,
                filename: "illustration.png", mediaType: "image/png", data: Data([1, 2, 3])))
            let metadata = try ResourceMetadata(reference: .init(object: reference.object, revision: .fresh()), name: "illustration",
                createdAt: now, modifiedAt: now)
            assets = [.init(reference: request, mutation: .create(try .init(metadata: metadata, content: content)))]
            let id = BodyBlockID.fresh()
            let relation = try RelationRef(id: .fresh(), source: .init(owner: bookmark.reference.object, position: .block(id)), target: .fixed(reference))
            blocks.append(try .init(id: id, content: .reference(kind: .resource, relation: relation)))
            let url = "https://example.test/image.png"
            images = [.init(block: id, source: url, finalURL: url, alt: "Image", outcome: .retained(reference))]
        }
        let document = try ContentDocument(owner: .init(object: bookmark.reference.object, kind: .bookmarkOffline),
            revision: intent.version.contentRevision, blocks: blocks)
        let snapshot = try BookmarkOfflineSnapshot(source: bookmark.reference, originalURL: bookmark.url, finalURL: final,
            capturedAt: now, document: document, images: images, omittedInteractiveContent: false)
        let value = try BookmarkOfflinePreparation(intent: intent, snapshot: snapshot, assets: assets)
        XCTAssertEqual(try store.prepareBookmarkOffline(value), .prepared(value))
        return value
    }

    private func commit(_ store: TemporaryTaskStore, _ entry: BookmarkOfflinePreparation) throws -> BookmarkOfflineSnapshot {
        guard case .committed(let result) = try store.publishBookmarkOffline(entry.intent.request) else {
            throw BookmarkOfflineError.invalidRequest
        }
        return result.output
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}

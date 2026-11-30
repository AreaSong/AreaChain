import ApplicationCore
import CoreContracts
import Domain
import LocalData
import TaskStoreCoding
import XCTest

final class SmartCollectionTests: XCTestCase {
    func testSmartSpecSurvivesReopenAndProjectsOnlyFourKindsWithoutMembers() throws {
        let fixture = try TaskStoreExamples(), writer = try fixture.open()
        let task = try ContentSearchExamples.task(writer)
        let record = try ContentSearchExamples.record(writer)
        let (resourceRequest, resource) = try ResourceExamples.stage(writer)
        _ = try ResourceExamples.output(writer.commitResource(resourceRequest))
        let time = try DomainExamples.instant(100)
        let bookmark = try BookmarkSnapshot(reference: .init(object: DomainExamples.numberedObject(431), revision: .fresh()),
            url: "https://example.test/item", title: "Reference", notes: "Own note", createdAt: time, modifiedAt: time)
        guard case .committed = try writer.commitBookmark(.init(reference: ref(), mutation: .create(bookmark))) else { return XCTFail("Bookmark") }
        let rule = query()
        let request = try newCollection(.smart(rule))
        let smart = try committed(writer.commitCollection(request))
        XCTAssertEqual(smart.query?.types, CollectionSnapshot.smartTypes)
        XCTAssertTrue(smart.members.isEmpty)
        _ = try tag(430, in: writer)
        try writer.close()
        let reader = try fixture.open(); defer { try? reader.close() }
        XCTAssertEqual(try reader.readCollection(smart.reference.object), smart)
        XCTAssertEqual(try reader.readCollectionResult(request.reference)?.output, smart)
        XCTAssertEqual(try reader.commitCollection(request), try reader.resolveCollection(request.reference))
        let shown = try reader.searchCollection(smart.reference, budget: .init(), cancellation: .init())
        let hits = try ContentSearchExamples.items(shown.search)
        XCTAssertEqual(Set(hits.map(\.kind)), CollectionSnapshot.smartTypes)
        let expected: Set<ObjectRef> = [task.definition.reference.object, record.metadata.reference.object,
            resource.metadata.reference.object, bookmark.reference.object]
        XCTAssertEqual(Set(hits.map(\.object.object)), expected)
        XCTAssertTrue(hits.allSatisfy { $0.locations == [.object] })
        XCTAssertEqual(try reader.openCollectionSearchHit(shown, object: record.metadata.reference.object, location: .object)
            .location?.object.document, record.document)
        let prior = try reader.readBusinessHistory()
        let partial = try reader.searchCollection(smart.reference, budget: .init(maxObjects: 1), cancellation: .init())
        XCTAssertEqual(partial.search.status, .partial(.objectBudget))
        XCTAssertEqual(try reader.readBusinessHistory(), prior)
    }

    func testQueryRevisionAndHistoryAreReversibleAndKindCannotChange() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let record = try ContentSearchExamples.record(store, index: 11, title: nil, blocks: [ContentSearchExamples.table("Needle")])
        _ = try ContentSearchExamples.task(store, index: 12)
        let first = try committed(store.commitCollection(newCollection(.smart(query("needle", types: [.record])))))
        let snapshot = try store.searchCollection(first.reference, budget: .init(), cancellation: .init())
        XCTAssertEqual(snapshot.search.knownCount, 1)
        let revision = try revised(first, contents: .smart(query("needle", types: [.task])), title: "Updated")
        let update = LocalCollectionRequest(reference: ref(), mutation: .replace(revision, expectedRevision: first.reference.revision))
        let changed = try committed(other.commitCollection(update))
        let recordHit = try XCTUnwrap(snapshot.search.hit(for: record.metadata.reference.object))
        XCTAssertThrowsError(try store.openCollectionSearchHit(snapshot, object: record.metadata.reference.object,
            location: XCTUnwrap(recordHit.locations.first))) { XCTAssertEqual($0 as? ContentSearchError, .staleHit) }
        let undone = try history(.undo, in: store)
        XCTAssertEqual(undone.title, first.title)
        XCTAssertEqual(undone.query, first.query)
        let redone = try history(.redo, in: store)
        XCTAssertEqual(redone.query, changed.query)
        XCTAssertEqual(redone.title, changed.title)
        XCTAssertEqual(try store.readCollectionResult(update.reference)?.baseline, first)
        XCTAssertEqual(try store.readCollectionResult(update.reference)?.output, changed)

        let conversion = LocalCollectionRequest(reference: ref(), mutation: .replace(
            try revised(redone, contents: .manual([])), expectedRevision: redone.reference.revision))
        XCTAssertEqual(try store.commitCollection(conversion), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveCollection(conversion.reference))
        let changedLocale = ContentSearchQuery(library: redone.reference.object.library, text: "needle",
            localeIdentifier: "tr_TR", types: [.task])
        let localeChange = LocalCollectionRequest(reference: ref(), mutation: .replace(
            try revised(redone, contents: .smart(changedLocale)), expectedRevision: redone.reference.revision))
        XCTAssertEqual(try store.commitCollection(localeChange), .rejected(.invalidInput))
        XCTAssertNil(try store.resolveCollection(localeChange.reference))
        XCTAssertEqual(try store.readCollection(redone.reference.object), redone)
        XCTAssertThrowsError(try newCollection(.smart(query(types: [.collection, .record]))))
    }

    func testTagRecyclingDoesNotDamageSavedQueryAndCollectionRestorationDoesNotRunIt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let record = try ContentSearchExamples.record(store, index: 11)
        let a = try tag(430, in: store), b = try tag(431, in: store)
        let object = record.metadata.reference.object
        _ = try attach(a, to: object, in: store)
        let edge = try attach(b, to: object, in: store)
        let criteria = query(tags: [a.reference.object, b.reference.object])
        let smart = try committed(store.commitCollection(newCollection(.smart(criteria))))
        let shown = try store.searchCollection(smart.reference, budget: .init(), cancellation: .init())
        XCTAssertEqual(shown.search.knownCount, 1)
        _ = try attach(b, to: object, prior: edge, linked: false, in: other)
        XCTAssertEqual(try store.readRecord(object)?.metadata.reference, record.metadata.reference)
        XCTAssertThrowsError(try store.verifyCollectionSearchHit(shown, object: object, location: .object)) {
            XCTAssertEqual($0 as? ContentSearchError, .staleHit)
        }
        let inactive = try setRecycled(a, true, time: 201, in: other)
        XCTAssertThrowsError(try store.searchCollection(smart.reference, budget: .init(), cancellation: .init())) {
            XCTAssertEqual($0 as? ContentSearchError, .unavailableTag)
        }
        XCTAssertEqual(try store.commitCollection(newCollection(.smart(criteria))), .rejected(.referenceUnavailable))
        XCTAssertEqual(try store.readCollection(smart.reference.object)?.query, smart.query)
        let marked = try recycle(smart, deleted: true, time: 300, in: store)
        XCTAssertEqual(marked.query, smart.query)
        XCTAssertThrowsError(try store.searchCollection(marked.reference, budget: .init(), cancellation: .init()))
        let restored = try recycle(marked, deleted: false, time: 301, in: store)
        XCTAssertEqual(restored.query, smart.query)
        XCTAssertThrowsError(try store.searchCollection(restored.reference, budget: .init(), cancellation: .init())) {
            XCTAssertEqual($0 as? ContentSearchError, .unavailableTag)
        }
        _ = try setRecycled(inactive, false, time: 302, in: other)
        XCTAssertEqual(try store.searchCollection(restored.reference, budget: .init(), cancellation: .init()).search.knownCount, 0)
    }

    func testCollectionResultsCannotBeReboundAcrossTwoIdenticalQueriesOrOrdinarySearch() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let record = try ContentSearchExamples.record(store)
        _ = try ContentSearchExamples.task(store, index: 4)
        let a = try committed(store.commitCollection(newCollection(.smart(query()))))
        let b = try committed(store.commitCollection(newCollection(.smart(query()))))
        let result = try store.searchCollection(a.reference, budget: .init(), cancellation: .init())
        let mixed = CollectionSearchSnapshot(collection: b.reference, search: result.search)
        let object = record.metadata.reference.object
        XCTAssertThrowsError(try store.openCollectionSearchHit(mixed, object: object, location: .object))
        XCTAssertThrowsError(try store.openSearchHit(result.search, object: object, location: .object))
        let current = try store.search(.init(query: XCTUnwrap(b.query)), cancellation: .init())
        XCTAssertThrowsError(try store.openCollectionSearchHit(.init(collection: b.reference, search: current), object: object, location: .object))
        XCTAssertEqual(try store.openCollectionSearchHit(result, object: object, location: .object).hit.object.object, object)
        let ordinaryQuery = query("ordinary")
        let plain = ContentSearchSnapshot(query: ordinaryQuery, hits: [], status: .complete, scannedObjects: 0)
        let bytes = try PipelineRunCoding.encode(plain)
        XCTAssertEqual(try PipelineRunCoding.encode(PipelineRunCoding.search(from: bytes, query: ordinaryQuery)), bytes)
        let originOnly = ContentSearchSnapshot(query: ordinaryQuery, hits: [], status: .complete,
            scannedObjects: 0, collectionOrigin: a.reference)
        XCTAssertFalse(originOnly.query.hasFilters)
        XCTAssertThrowsError(try PipelineRunCoding.encode(originOnly)) { XCTAssertEqual($0 as? PipelineRunError, .invalidOutput) }
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func query(_ text: String = "", types: Set<ContentSearchObjectKind>? = nil, tags: Set<ObjectRef> = []) -> ContentSearchQuery {
        .init(library: DomainExamples.scope.library, text: text, localeIdentifier: "en_US", types: types, directTags: tags)
    }
    private func newCollection(_ contents: CollectionContents) throws -> LocalCollectionRequest {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let time = try DomainExamples.instant(100)
        return try .init(reference: ref(), mutation: .create(.init(reference: .init(object: object, revision: .fresh()), title: "Needle",
            createdAt: time, modifiedAt: time, contents: contents)))
    }
    private func revised(_ old: CollectionSnapshot, contents: CollectionContents, title: String? = nil) throws -> CollectionSnapshot {
        try .init(reference: .init(object: old.reference.object, revision: .fresh()), title: title ?? old.title,
            createdAt: old.createdAt, modifiedAt: DomainExamples.instant(200), contents: contents)
    }
    private func committed(_ outcome: CommitOutcome<CollectionSnapshot>) throws -> CollectionSnapshot {
        guard case .committed(let receipt) = outcome else { throw TaskPersistenceError.corruptRecord }
        return receipt.output
    }
    private func history(_ direction: BusinessHistoryDirection, in store: TemporaryTaskStore) throws -> CollectionSnapshot {
        guard case .ready(let candidate) = try store.readBusinessHistory().availability(direction),
              case .committed(let receipt) = try store.commitBusinessHistory(.init(reference: ref(), direction: direction,
                candidate: candidate, newRevision: .fresh(), time: DomainExamples.instant(300))),
              case .collection(let result) = receipt.output.output else { throw TaskPersistenceError.corruptRecord }
        return result
    }
    private func tag(_ index: Int, in store: TemporaryTaskStore) throws -> LibraryTag {
        let tag = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(index), revision: .fresh()), name: "Tag \(index)")
        return try saveTag(.create(tag), in: store).tag
    }
    private func attach(_ tag: LibraryTag, to object: ObjectRef, prior: TagMembership? = nil, linked: Bool = true,
                        in store: TemporaryTaskStore) throws -> TagMembership {
        let edge = TagMembership(tag: tag.reference.object, member: .init(object: object, kind: .record),
            id: prior?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
        return try XCTUnwrap(saveTag(.membership(.init(tag: tag.reference, expectedRevision: prior?.revision, proposed: edge)), in: store).membership)
    }
    private func setRecycled(_ value: LibraryTag, _ recycled: Bool, time: Double, in store: TemporaryTaskStore) throws -> LibraryTag {
        try saveTag(.lifecycle(.init(expected: value.reference, newRevision: .fresh(), isRecycled: recycled,
            effectiveAt: DomainExamples.instant(time))), in: store).tag
    }
    private func saveTag(_ mutation: TagMutation, in store: TemporaryTaskStore) throws -> TagStoredValue {
        guard case .committed(let receipt) = try store.commitTag(.init(reference: ref(), mutation: mutation)) else {
            throw TaskPersistenceError.corruptRecord
        }
        return receipt.output
    }
    private func recycle(_ value: CollectionSnapshot, deleted: Bool, time: Double, in store: TemporaryTaskStore) throws -> CollectionSnapshot {
        let at = try DomainExamples.instant(time)
        let change = CollectionDeletion(object: value.reference.object, expectedRevision: value.reference.revision, newRevision: .fresh(),
            modifiedAt: at, effectiveAt: at)
        return try committed(store.commitCollection(.init(reference: ref(), mutation: deleted ? .delete(change) : .restore(change))))
    }
}

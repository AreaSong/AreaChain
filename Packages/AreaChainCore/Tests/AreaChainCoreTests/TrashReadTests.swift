import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class TrashReadTests: XCTestCase {
    func testOneCursorPagesAllSixKindsByDisplayNameAndThenIdentity() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let z = try tombstoneTask(ContentSearchExamples.task(store, index: 0, title: "Z"), store: store)
        let a = try tombstoneTask(ContentSearchExamples.task(store, index: 1, title: "A"), store: store)
        let otherA = try tombstoneTask(ContentSearchExamples.task(store, index: 2, title: "A"), store: store)
        try seedOtherKinds(in: store)
        let query = TrashQuery(text: ContentSearchExamples.query(""), sort: .name)
        var cursor: TrashCursor?
        var ordered: [TrashListItem] = []
        repeat {
            let page = try store.readTrashPage(query, limit: 2, scanLimit: 9, after: cursor)
            XCTAssertLessThanOrEqual(page.items.count, 2)
            ordered += page.items
            cursor = page.next
        } while cursor != nil
        XCTAssertEqual(ordered.prefix(3).map(\.tombstone), [a, otherA, z])
        XCTAssertEqual(ordered.map(\.kind), [.task, .task, .task, .record, .resource, .bookmark, .collection, .tag])
        XCTAssertNil(ordered[3].name)
        XCTAssertEqual(ordered[4].name, "Resource 0")
        XCTAssertEqual(ordered[5].name, "https://example.test/literal-address")
        XCTAssertEqual(try store.readTrashTarget(.object(ordered[5].tombstone.object, kind: nil)), ordered[5])
        XCTAssertThrowsError(try store.readTrashTarget(.name("A", kind: .task))) {
            XCTAssertEqual($0 as? TrashReadError, .ambiguousName)
        }
        XCTAssertThrowsError(try store.readTrashTarget(.object(ordered[5].tombstone.object, kind: .record)))
        let notes = TrashQuery(text: ContentSearchExamples.query("own note"))
        XCTAssertEqual(try store.readTrashPage(notes, limit: 10, scanLimit: 20, after: nil).items.map(\.kind), [.resource])
        let address = TrashQuery(text: ContentSearchExamples.query("literal-address"))
        XCTAssertEqual(try store.readTrashPage(address, limit: 10, scanLimit: 20, after: nil).items.map(\.kind), [.bookmark])
    }

    func testBodyFindKeepsScanningPastEmptyPageAndDoesNotFollowReferences() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let source = try ContentSearchExamples.record(store, index: 4, title: nil,
            blocks: [DocumentExamples.paragraph(0, "Only the untitled record owns this NÉEDLE")])
        let block = BodyBlockID.fresh(), owner = DomainExamples.numberedObject(0)
        let relation = try RelationRef(id: .fresh(), source: .init(owner: owner, position: .block(block)),
            target: .current(source.metadata.reference.object))
        let reference = try ContentBlock(id: block, content: .reference(kind: .object, relation: relation))
        let task = try ContentSearchExamples.task(store, title: "A reference", blocks: [reference])
        _ = try tombstoneTask(task, store: store)
        _ = try recordTombstone(store, source)
        let query = TrashQuery(text: ContentSearchExamples.query("needle"))
        let first = try store.readTrashPage(query, limit: 3, scanLimit: 1, after: nil)
        XCTAssertTrue(first.items.isEmpty)
        let continuation = try XCTUnwrap(first.next)
        let second = try store.readTrashPage(query, limit: 3, scanLimit: 1, after: continuation)
        XCTAssertEqual(second.items.map(\.tombstone.object), [source.metadata.reference.object])
        XCTAssertNil(second.next)
        XCTAssertTrue(try ContentSearchExamples.search(store).completeHits(of: .record)?.isEmpty == true)
        XCTAssertThrowsError(try store.readTrashPage(.init(text: ContentSearchExamples.query("needle"), kind: .record),
            limit: 3, scanLimit: 1, after: continuation)) { XCTAssertEqual($0 as? TrashReadError, .staleCursor) }
    }

    func testScopeAndConnectionAreBoundAndConcurrentRestoreInvalidatesCursor() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let task = try ContentSearchExamples.task(first, index: 0, title: "first")
        let observed = try tombstoneTask(task, store: first)
        _ = try tombstoneTask(ContentSearchExamples.task(first, index: 1, title: "second"), store: first)
        let query = TrashQuery(text: ContentSearchExamples.query(""))
        let cursor = try XCTUnwrap(first.readTrashPage(query, limit: 1, scanLimit: 1, after: nil).next)
        XCTAssertThrowsError(try second.readTrashPage(query, limit: 1, scanLimit: 1, after: cursor)) {
            XCTAssertEqual($0 as? TrashReadError, .staleCursor)
        }
        let alteredLibrary = TrashQuery(text: .init(library: .fresh(), text: ""))
        XCTAssertThrowsError(try first.readTrashPage(alteredLibrary, limit: 10, scanLimit: 10, after: nil)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
        let foreign = ObjectRef(library: .fresh(), object: observed.object.object)
        XCTAssertThrowsError(try first.readTrashTarget(.object(foreign, kind: nil)))
        let restore = TaskLifecycleRequest(reference: request(), expected: observed, revision: .fresh(), recycled: false,
            effectiveAt: try DomainExamples.instant(100))
        let restored = try value(second.commitTaskLifecycle(restore))
        XCTAssertThrowsError(try first.readTrashPage(query, limit: 1, scanLimit: 1, after: cursor)) {
            XCTAssertEqual($0 as? TrashReadError, .staleCursor)
        }
        XCTAssertThrowsError(try first.readTrashTarget(.object(observed.object, kind: .task)))
        _ = try value(second.commitTaskLifecycle(.init(reference: request(), expected: restored.definition.reference,
            revision: .fresh(), recycled: true, effectiveAt: DomainExamples.instant(110))))
        XCTAssertThrowsError(try first.inspectRecycledTaskDefinition(observed))
        XCTAssertNotEqual(try first.readTrashTarget(.object(observed.object, kind: .task)).tombstone, observed)
    }

    func testRecentUsesAllSixTypesAndChangesSortWithANewCursor() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try tombstoneTask(ContentSearchExamples.task(store, title: "First alphabetically"), store: store)
        try seedOtherKinds(in: store, offsets: [.tag: 60, .record: 40, .resource: 30, .bookmark: 30, .collection: 10])
        let query = TrashQuery(text: ContentSearchExamples.query(""))
        let all = try store.readTrashPage(query, limit: 12, scanLimit: 12, after: nil)
        XCTAssertEqual(all.items.map(\.kind), [.tag, .record, .resource, .bookmark, .collection, .task])
        XCTAssertEqual(all.items.map(\.recycledAt), try [150.0, 130, 120, 120, 100, 90].map(DomainExamples.instant))
        let first = try store.readTrashPage(query, limit: 3, scanLimit: 6, after: nil)
        let cursor = try XCTUnwrap(first.next)
        let second = try store.readTrashPage(query, limit: 3, scanLimit: 6, after: cursor)
        XCTAssertEqual(first.items + second.items, all.items)
        XCTAssertNil(second.next)
        let names = TrashQuery(text: query.text, sort: .name)
        XCTAssertThrowsError(try store.readTrashPage(names, limit: 3, scanLimit: 6, after: cursor)) {
            XCTAssertEqual($0 as? TrashReadError, .staleCursor)
        }
        XCTAssertEqual(try store.readTrashPage(names, limit: 1, scanLimit: 6, after: nil).items.first?.kind, .task)
    }

    private func seedOtherKinds(in store: TemporaryTaskStore, offsets: [ContentSearchObjectKind: Double] = [:]) throws {
        func at(_ kind: ContentSearchObjectKind) throws -> Instant { try DomainExamples.instant(90 + (offsets[kind] ?? 0)) }
        let record = try ContentSearchExamples.record(store, title: nil)
        _ = try recordTombstone(store, record, dated: at(.record))
        let (create, resource) = try ResourceExamples.stage(store)
        _ = try value(store.commitResource(create))
        let time = try DomainExamples.instant(90)
        _ = try value(store.commitResource(.init(reference: request(), mutation: .setRecycled(.init(expected: resource.metadata.reference,
            newRevision: .fresh(), modifiedAt: time, recycled: true, effectiveAt: at(.resource))))))
        let bookmark = try BookmarkSnapshot(reference: reference(), url: "https://example.test/literal-address",
            title: nil, notes: "Source note", createdAt: time, modifiedAt: time)
        _ = try value(store.commitBookmark(.init(reference: request(), mutation: .create(bookmark))))
        _ = try value(store.commitBookmark(.init(reference: request(), mutation: .setRecycled(.init(object: bookmark.reference.object,
            expected: bookmark.reference.revision, revision: .fresh(), modifiedAt: time, recycled: true, effectiveAt: at(.bookmark))))))
        let collection = try ManualCollectionSnapshot(reference: reference(), title: "Shelf", createdAt: time, modifiedAt: time, members: [])
        _ = try value(store.commitCollection(.init(reference: request(), mutation: .create(collection))))
        _ = try value(store.commitCollection(.init(reference: request(), mutation: .delete(.init(object: collection.reference.object,
            expectedRevision: collection.reference.revision, newRevision: .fresh(), modifiedAt: time, effectiveAt: at(.collection))))))
        let tag = try LibraryTag(reference: reference(), name: "标签")
        _ = try value(store.commitTag(.init(reference: request(), mutation: .create(tag))))
        _ = try value(store.commitTag(.init(reference: request(), mutation: .lifecycle(.init(expected: tag.reference,
            newRevision: .fresh(), isRecycled: true, effectiveAt: at(.tag))))))
    }

    private func recordTombstone(_ store: TemporaryTaskStore, _ record: RecordAggregateSnapshot, dated: Instant? = nil) throws
        -> RecordAggregateSnapshot {
        try value(store.commitRecord(.init(reference: request(), mutation: .setRecycled(.init(expected: record.metadata.reference,
            newRevision: .fresh(), modifiedAt: DomainExamples.instant(90), recycled: true, effectiveAt: dated ?? DomainExamples.instant(90))))))
    }

    private func tombstoneTask(_ task: TaskAggregateSnapshot, store: TemporaryTaskStore) throws -> ObjectRevisionRef {
        try value(store.commitTaskLifecycle(.init(reference: request(), expected: task.definition.reference, revision: .fresh(),
            recycled: true, effectiveAt: DomainExamples.instant(90)))).definition.reference
    }

    private func value<T>(_ outcome: CommitOutcome<T>) throws -> T {
        guard case .committed(let receipt) = outcome else { throw TaskPersistenceError.corruptRecord }
        return receipt.output
    }

    private func request() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func reference() -> ObjectRevisionRef { .init(object: .init(library: DomainExamples.scope.library, object: .fresh()), revision: .fresh()) }
}

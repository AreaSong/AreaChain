import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import LocalData
import GRDB
import TaskStoreCoding
import XCTest

final class TagDirectoryTests: XCTestCase {
    func testFiveDirectKindsKeepContentAndAppearOnlyThroughRealRelationships() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let task = try TaskAggregateExamples.snapshot(21, title: "Cafe\u{0301}", body: "Original #Literal")
        _ = try store.commit(TaskAggregateExamples.request(.create(task)))
        let record = try RecordPersistenceExamples.snapshot(22, title: "Record")
        _ = try store.commitRecord(.init(reference: ref(), mutation: .create(record)))
        let (resourceRequest, resource) = try ResourceExamples.stage(store, index: 23)
        _ = try store.commitResource(resourceRequest)
        let bookmark = try makeBookmark()
        _ = try store.commitBookmark(.init(reference: ref(), mutation: .create(bookmark)))
        let at = try DomainExamples.instant(10)
        let collection = try ManualCollectionSnapshot(reference: revision(25), title: "Collection",
            createdAt: at, modifiedAt: at, members: [])
        _ = try store.commitCollection(.init(reference: ref(), mutation: .create(collection)))
        let members: [TagMemberRef] = [.init(object: task.definition.reference.object, kind: .task),
            .init(object: record.metadata.reference.object, kind: .record), .init(object: resource.metadata.reference.object, kind: .resource),
            .init(object: bookmark.reference.object, kind: .bookmark), .init(object: collection.reference.object, kind: .collection)]
        let tag = try output(store.commitTag(request(.create(LibraryTag(reference: revision(19), name: "Zebra label"))))).tag
        XCTAssertEqual(try store.readTagTaskDefinition(name: "Café"), task.definition.reference.object)
        for member in members { _ = try output(store.commitTag(assign(tag, member: member))) }
        let find = try store.tagMembers(tag.reference.object, limit: 3, after: nil)
        let cursor = try XCTUnwrap(find.next)
        let more = try store.tagMembers(tag.reference.object, limit: 3, after: cursor)
        XCTAssertEqual(Set((find.items + more.items).map(\.relationship.member)), Set(members))
        for value in find.items + more.items {
            XCTAssertEqual(try store.readTaggedMember(tag.reference, member: value.relationship.member), value)
        }
        XCTAssertThrowsError(try store.listTags(recycled: false, limit: 3, after: cursor))
        let search = try store.search(.init(query: .init(library: tag.reference.object.library, text: tag.name)), cancellation: .init())
        XCTAssertEqual(search.knownCount, 1)
        let hit = try XCTUnwrap(search.hit(for: tag.reference.object))
        XCTAssertEqual(hit.kind, .tag); XCTAssertEqual(hit.locations, [.title]); XCTAssertNil(hit.documentVersion)
        let opened = try store.openSearchHit(search, object: tag.reference.object, location: .title)
        XCTAssertNil(opened.location)
        XCTAssertEqual(try store.readTask(task.occurrence.reference), task)
        XCTAssertEqual(try store.readRecord(record.metadata.reference.object), record)
        XCTAssertEqual(try store.readResource(resource.metadata.reference.object), resource)
        XCTAssertEqual(try store.readBookmark(bookmark.reference.object), bookmark)
        XCTAssertEqual(try store.readCollection(collection.reference.object), collection)
        let history = try store.readBusinessHistory()
        XCTAssertEqual(history.events.filter { $0.kind == .tag }.count, 6)
        guard case .blocked = history.undo else { return XCTFail("应明确停止跨过标签修改") }
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.tagMembers(tag.reference.object, limit: 50, after: nil).items.count, 5)
    }

    func testRecycleKeepsEdgesAndRestoreRequiresAvailableName() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let task = try TaskAggregateExamples.snapshot(21)
        _ = try first.commit(TaskAggregateExamples.request(.create(task)))
        let member = TagMemberRef(object: task.definition.reference.object, kind: .task)
        let firstTag = try LibraryTag(reference: revision(19), name: " Café ")
        _ = try first.commitTag(request(.create(firstTag)))
        let attach = assign(firstTag, member: member)
        let edge = try XCTUnwrap(output(first.commitTag(attach)).membership)
        let originalSearch = try first.search(.init(query: .init(library: firstTag.reference.object.library, text: "Café")), cancellation: .init())
        let retired = try output(first.commitTag(lifecycle(firstTag, recycle: true))).tag
        XCTAssertNil(try second.readTag(.name("café")))
        XCTAssertEqual(try second.readTag(.recycledName("CAFE\u{0301}")), retired)
        XCTAssertEqual(try second.tags(on: member, limit: 9, after: nil).items, [])
        XCTAssertThrowsError(try second.tagMembers(retired.reference.object, limit: 9, after: nil))
        XCTAssertNil(try second.readTaggedMember(firstTag.reference, member: member))
        XCTAssertThrowsError(try second.openSearchHit(originalSearch, object: retired.reference.object, location: .title))
        let replacement = try LibraryTag(reference: revision(20), name: "Ｃａｆｅ\u{0301}")
        _ = try second.commitTag(request(.create(replacement)))
        let collision = try lifecycle(retired, recycle: false)
        XCTAssertEqual(try second.commitTag(collision), .rejected(.invalidInput))
        XCTAssertNil(try second.resolveTag(collision.reference))
        let edit = TagRename(expected: retired.reference, newRevision: .fresh(), name: "Archived label")
        let renamed = try output(second.commitTag(request(.rename(edit)))).tag
        let restored = try output(second.commitTag(lifecycle(renamed, recycle: false))).tag
        XCTAssertEqual(restored.reference.object, firstTag.reference.object)
        XCTAssertEqual(try second.readTag(.name("café")), replacement)
        XCTAssertEqual(try second.readTagMembership(restored.reference.object, member: member), edge)
        XCTAssertEqual(try output(second.commitTag(attach)).tag, firstTag)
    }

    func testStaleEdgeNoChangeAndRawRequestIdentity() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let task = try TaskAggregateExamples.snapshot(21)
        _ = try first.commit(TaskAggregateExamples.request(.create(task)))
        let member = TagMemberRef(object: task.definition.reference.object, kind: .task)
        let tag = try LibraryTag(reference: revision(19), name: "Work")
        let creation = request(.create(tag))
        _ = try first.commitTag(creation)
        XCTAssertEqual(try first.resolve(creation.reference), .rejected(.requestIdentityMismatch))
        let created = try output(first.commitTag(assign(tag, member: member)))
        let firstEdge = try XCTUnwrap(created.membership)
        let denied = try second.commitTag(assign(tag, member: member))
        XCTAssertEqual(denied, .rejected(.expectedStateMismatch))
        let removed = try output(second.commitTag(assign(tag, member: member, before: firstEdge, linked: false)))
        let removedEdge = try XCTUnwrap(removed.membership)
        XCTAssertEqual(try first.commitTag(assign(tag, member: member, before: firstEdge)), .rejected(.expectedStateMismatch))
        let renewed = try output(first.commitTag(assign(tag, member: member, before: removedEdge)))
        XCTAssertEqual(renewed.membership?.id, firstEdge.id)
        let noop = try first.commitTag(assign(tag, member: member, before: renewed.membership))
        guard case .noChange = noop else { return XCTFail("重复链接应无变化") }
        let edit = TagRename(expected: tag.reference, newRevision: .fresh(), name: "Café")
        let rename = request(.rename(edit))
        _ = try first.commitTag(rename)
        let altered = LocalTagRequest(reference: rename.reference,
            mutation: .rename(.init(expected: tag.reference, newRevision: edit.newRevision, name: "Cafe\u{0301}")))
        XCTAssertEqual(try second.commitTag(altered), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try second.readBusinessHistory().events.filter { $0.kind == .tag }.count, 5)
    }

    func testPreparedObjectCannotBeTakenAndMissingRootCannotMasqueradeAsNoChange() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let capture = try CaptureExamples.input()
        let durable = try CaptureExamples.prepared(store.prepareCapturedImport(capture, bytes: CaptureExamples.Source()))
        let reserved = try LibraryTag(reference: .init(object: durable.request.mutation.target, revision: .fresh()), name: "Other")
        XCTAssertEqual(try store.commitTag(request(.create(reserved))), .rejected(.requestIdentityMismatch))
        let tag = try LibraryTag(reference: revision(19), name: "Actual")
        _ = try store.commitTag(request(.create(tag)))
        let missing = TagMemberRef(object: revision(100).object, kind: .task)
        let forged = assign(tag, member: missing, linked: false)
        XCTAssertEqual(try store.commitTag(forged), .rejected(.referenceUnavailable))
        let baseline = try TagCoding.encode(TagStoredValue(tag: tag))
        try store.queue.write { db in
            try db.execute(sql: "INSERT INTO requests (library,invocation,request,kind,input,baseline,output) VALUES (?,?,?,'tag',?,?,?)",
                arguments: BookmarkOfflineRows.key(forged.reference) + [try TagCoding.encode(forged), baseline, baseline])
        }
        XCTAssertThrowsError(try store.readTag(.name("Actual"))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    private func revision(_ index: Int) -> ObjectRevisionRef { .init(object: DomainExamples.numberedObject(index), revision: .fresh()) }
    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func request(_ mutation: TagMutation) -> LocalTagRequest { .init(reference: ref(), mutation: mutation) }

    private func assign(_ tag: LibraryTag, member: TagMemberRef, before: TagMembership? = nil, linked: Bool = true) -> LocalTagRequest {
        let edge = TagMembership(tag: tag.reference.object, member: member, id: before?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
        return request(.membership(.init(tag: tag.reference, expectedRevision: before?.revision, proposed: edge)))
    }

    private func lifecycle(_ tag: LibraryTag, recycle: Bool) throws -> LocalTagRequest {
        try request(.lifecycle(.init(expected: tag.reference, newRevision: .fresh(), isRecycled: recycle, effectiveAt: DomainExamples.instant(42))))
    }

    private func output(_ outcome: CommitOutcome<TagStoredValue>) throws -> TagStoredValue {
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): return value.output
        case .noChange(let value): return value.output
        default: XCTFail("应确认保存的标签"); throw LibraryTagError.unavailable
        }
    }

    private func makeBookmark() throws -> BookmarkSnapshot {
        let at = try DomainExamples.instant(10)
        return try .init(reference: revision(24), url: "https://example.test/", title: "Link", notes: "", createdAt: at, modifiedAt: at)
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import TaskStoreCoding
import XCTest

final class ContentSearchFilterTests: XCTestCase {
    func testTypesFilterBeforeBudgetAndUseOwnBodyAndTableText() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try ContentSearchExamples.task(store, index: 0)
        let owner = try RecordPersistenceExamples.snapshot(102).metadata.reference.object
        let original = try ContentSearchExamples.record(store, index: 101, title: nil, blocks: [ContentSearchExamples.table("NÉédle")])
        let blockID = DocumentExamples.block(2)
        let edge = try RelationRef(id: .fresh(), source: .init(owner: owner, position: .block(blockID)),
            target: .current(original.metadata.reference.object))
        let ref = try ContentBlock(id: blockID, content: .reference(kind: .object, relation: edge))
        _ = try ContentSearchExamples.record(store, index: 102, title: nil, blocks: [ref])
        let criteria = query(text: "needle", types: [.record])
        let found = try store.search(.init(query: criteria, budget: .init(maxObjects: 1)), cancellation: .init())
        XCTAssertEqual(found.status, .partial(.objectBudget))
        XCTAssertEqual(found.scannedObjects, 1)
        let hit = try XCTUnwrap(found.hit(for: original.metadata.reference.object))
        guard case .body(let table) = hit.locations.first else { return XCTFail("Expected the actual table-cell match") }
        XCTAssertEqual(try store.openSearchHit(found, object: hit.object.object, location: .body(table)).location?.location, table)
        let all = try search(criteria, in: store)
        XCTAssertEqual(all.knownCount, 1)

        let union = try search(query(types: [.record, .task]), in: store)
        XCTAssertEqual(Set(try ContentSearchExamples.items(union).map(\.kind)), [.record, .task])
        let object = original.metadata.reference.object
        XCTAssertEqual(union.hit(for: object)?.locations, [.object])
        XCTAssertEqual(try store.openSearchHit(union, object: object, location: .object).location?.location.position, .object)
        XCTAssertThrowsError(try store.openSearchHit(union, object: object, location: .title)) {
            XCTAssertEqual($0 as? ContentSearchError, .invalidLocation)
        }
    }

    func testTagIntersectionAndExternalEdgeChangeInvalidateFrozenResultsWithoutObjectRevisionChange() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let first = try ContentSearchExamples.record(store, index: 101), second = try ContentSearchExamples.record(store, index: 102)
        let excluded = try ContentSearchExamples.record(store, index: 103)
        let a = try tag(201, in: store), b = try tag(202, in: store)
        let firstID = first.metadata.reference.object, secondID = second.metadata.reference.object
        _ = try link(a, to: firstID, in: store)
        let edge = try link(b, to: firstID, in: store)
        _ = try link(a, to: secondID, in: store)
        _ = try link(b, to: secondID, in: store)
        _ = try link(a, to: excluded.metadata.reference.object, in: store)
        let criteria = query(tags: [a.reference.object, b.reference.object])
        let snapshot = try search(criteria, in: store)
        let page = try snapshot.page(query: criteria, limit: 1)
        let next = try XCTUnwrap(page.next)
        XCTAssertEqual(try store.searchPage(snapshot, after: next, limit: 1).items.count, 1)
        XCTAssertEqual(try ContentSearchExamples.items(snapshot).map(\.object.object), [firstID, secondID])

        _ = try link(b, to: firstID, prior: edge, linked: false, in: other)
        XCTAssertEqual(try store.readRecord(firstID)?.metadata.reference, first.metadata.reference)
        XCTAssertThrowsError(try store.openSearchHit(snapshot, object: firstID, location: .object)) {
            XCTAssertEqual($0 as? ContentSearchError, .staleHit)
        }
        XCTAssertThrowsError(try store.searchPage(snapshot, after: next, limit: 1)) {
            XCTAssertEqual($0 as? ContentSearchError, .cursorMismatch)
        }
        let renamed = try saved(other.commitTag(.init(reference: ref(), mutation: .rename(.init(expected: b.reference,
            newRevision: .fresh(), name: "Renamed"))))).tag
        XCTAssertEqual(renamed.reference.object, b.reference.object)
        let fresh = try search(criteria, in: store)
        XCTAssertEqual(try ContentSearchExamples.items(fresh).map(\.object.object), [secondID])
        let recycled = try saved(other.commitTag(.init(reference: ref(), mutation: .lifecycle(.init(expected: renamed.reference,
            newRevision: .fresh(), isRecycled: true, effectiveAt: DomainExamples.instant(200)))))).tag
        XCTAssertThrowsError(try search(criteria, in: store)) { XCTAssertEqual($0 as? ContentSearchError, .unavailableTag) }
        XCTAssertThrowsError(try store.openSearchHit(fresh, object: secondID, location: .object)) {
            XCTAssertEqual($0 as? ContentSearchError, .unavailableTag)
        }
        _ = try saved(other.commitTag(.init(reference: ref(), mutation: .lifecycle(.init(expected: recycled.reference,
            newRevision: .fresh(), isRecycled: false, effectiveAt: DomainExamples.instant(300))))))
        XCTAssertEqual(try ContentSearchExamples.items(search(criteria, in: store)).map(\.object.object), [secondID])
    }

    func testUnavailableAndForeignTagAreNotIgnoredOrCreated() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let record = try ContentSearchExamples.record(store, index: 101)
        for object in [record.metadata.reference.object, DomainExamples.numberedObject(211)] {
            XCTAssertThrowsError(try search(query(text: "needle", tags: [object]), in: store)) {
                XCTAssertEqual($0 as? ContentSearchError, .unavailableTag)
            }
        }
        let foreign = ObjectRef(library: .fresh(), object: .fresh())
        XCTAssertThrowsError(try search(query(tags: [foreign]), in: store)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        XCTAssertThrowsError(try search(query(types: []), in: store)) { XCTAssertEqual($0 as? ContentSearchError, .invalidQuery) }
        XCTAssertThrowsError(try search(query(), in: store)) { XCTAssertEqual($0 as? ContentSearchError, .invalidQuery) }
        XCTAssertTrue(try store.listTags(recycled: false, limit: 10, after: nil).items.isEmpty)
    }

    func testFilteredResourceMetadataVerificationDoesNotReadManagedBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (request, resource) = try ResourceExamples.stage(store)
        _ = try ResourceExamples.output(store.commitResource(request))
        let snapshot = try search(query(types: [.resource]), in: store)
        let object = resource.metadata.reference.object
        try FileManager.default.removeItem(at: ResourceExamples.blob(fixture, resource.content))
        try store.verifySearchHit(snapshot, object: object, location: .object)
        XCTAssertThrowsError(try store.openSearchHit(snapshot, object: object, location: .object)) {
            XCTAssertEqual($0 as? ResourceValidation, .missingBytes)
        }
    }

    func testLegacyPipelineEncodingRejectsFilteredInputsAndKeepsOldRunShape() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        _ = try ContentSearchExamples.task(store)
        let criteria = query(types: [.task]), filtered = try search(criteria, in: store)
        let source = "/search query needle | search tasks | task complete"
        guard case .command(let syntax) = try CommandParser.parse(source) else { return XCTFail("Expected pipeline syntax") }
        let bound = try CommandBinder.bind(syntax, registrations: PipelineCompletionContract.legacyRegistrations)
        let id = InvocationID.fresh(), time = try DomainExamples.instant(100)
        let filteredIntent = PipelineRunIntent(id: id, source: source, steps: bound.steps, query: .init(query: criteria), submittedAt: time)
        XCTAssertThrowsError(try PipelineRunCoding.encode(filteredIntent)) { XCTAssertEqual($0 as? PipelineRunError, .unsupportedPlan) }
        XCTAssertThrowsError(try store.beginPipelineRun(filteredIntent)) { XCTAssertEqual($0 as? PipelineRunError, .unsupportedPlan) }
        XCTAssertNil(try store.readPipelineRun(id))
        XCTAssertThrowsError(try PipelineRunCoding.encode(filtered)) { XCTAssertEqual($0 as? PipelineRunError, .invalidOutput) }
        let plain = PipelineRunIntent(id: id, source: source, steps: bound.steps,
            query: .init(query: query(text: "needle")), submittedAt: time)
        let original = try PipelineRunCoding.encode(plain)
        XCTAssertEqual(try PipelineRunCoding.encode(PipelineRunCoding.intent(from: original, steps: bound.steps)), original)
        guard case .confirmed = try store.beginPipelineRun(plain) else { return XCTFail("Old text-only pipeline did not persist") }
        XCTAssertEqual(try store.readPipelineRun(id)?.intent, plain)
    }

    private func query(text: String = "", types: Set<ContentSearchObjectKind>? = nil, tags: Set<ObjectRef> = []) -> ContentSearchQuery {
        .init(library: DomainExamples.scope.library, text: text, localeIdentifier: "en_US", types: types, directTags: tags)
    }
    private func search(_ criteria: ContentSearchQuery, in store: TemporaryTaskStore) throws -> ContentSearchSnapshot {
        try store.search(.init(query: criteria), cancellation: .init())
    }
    private func tag(_ index: Int, in store: TemporaryTaskStore) throws -> LibraryTag {
        let tag = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(index), revision: .fresh()), name: "Tag \(index)")
        return try saved(store.commitTag(.init(reference: ref(), mutation: .create(tag)))).tag
    }
    private func link(_ tag: LibraryTag, to object: ObjectRef, prior: TagMembership? = nil, linked: Bool = true,
                      in store: TemporaryTaskStore) throws -> TagMembership {
        let value = TagMembership(tag: tag.reference.object, member: .init(object: object, kind: .record),
            id: prior?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
        return try XCTUnwrap(saved(store.commitTag(.init(reference: ref(), mutation: .membership(.init(tag: tag.reference,
            expectedRevision: prior?.revision, proposed: value))))).membership)
    }
    private func saved(_ result: CommitOutcome<TagStoredValue>) throws -> TagStoredValue {
        guard case .committed(let receipt) = result else { throw TaskPersistenceError.corruptRecord }
        return receipt.output
    }
    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}

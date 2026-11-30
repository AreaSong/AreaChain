import ApplicationCore
import CoreContracts
import Domain
import LocalData
import XCTest

final class RecordLifecyclePersistenceTests: XCTestCase {
    func testRecycleHidesFromOrdinaryReadsAndRestoreKeepsDocumentAndStoredEdges() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let active = try seed(store, 0, "UniqueArchiveNeedle", at: 12)
        let other = try seed(store, 1, "Other record")
        let object = active.metadata.reference.object
        let linked = try link(store, source: other, target: .fixed(active.document.version))
        let collection = try collectionContaining(store, object)
        let search = try ContentSearchExamples.search(store, "UniqueArchiveNeedle")
        let recycle = try lifecycle(active, true, at: 30)
        let tombstone = try RecordPersistenceExamples.output(store.commitRecord(recycle))
        XCTAssertTrue(tombstone.metadata.isRecycled)
        XCTAssertEqual(tombstone.document, active.document)
        XCTAssertNil(try store.readRecord(object))
        XCTAssertNil(try store.readDocument(active.document.owner))
        XCTAssertNil(try store.readObjectDocument(object))
        XCTAssertThrowsError(try store.readRecordTarget(.name("UniqueArchiveNeedle")))
        XCTAssertThrowsError(try store.readLocation(.current(object), position: .object))
        XCTAssertThrowsError(try store.readLocation(.fixed(active.document.version), position: .object))
        XCTAssertThrowsError(try store.openSearchHit(search, object: object, location: .title))
        XCTAssertEqual(try ContentSearchExamples.search(store, "UniqueArchiveNeedle").knownCount, 0)
        let page = try store.listRecords(limit: 1)
        XCTAssertEqual(page.items, [linked]); XCTAssertNil(page.next)
        XCTAssertEqual(try store.listRecords(on: active.metadata.day, limit: 1, after: nil).items, [linked])
        XCTAssertEqual(try store.readCollection(collection.reference.object), collection)
        XCTAssertEqual(try store.readRecord(linked.metadata.reference.object), linked)
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.listRecycledRecords(limit: 1, after: nil).items, [tombstone])
        XCTAssertEqual(try RecordPersistenceExamples.output(XCTUnwrap(reopened.resolveRecord(recycle.reference))), tombstone)
        let restored = try RecordPersistenceExamples.output(reopened.commitRecord(lifecycle(tombstone, false, at: 40)))
        XCTAssertEqual(restored.metadata.reference.object, object)
        XCTAssertEqual(restored.metadata.day, active.metadata.day)
        XCTAssertEqual(restored.metadata.createdAt, active.metadata.createdAt)
        XCTAssertEqual(restored.document, active.document)
        XCTAssertFalse(restored.metadata.isRecycled)
        XCTAssertEqual(try reopened.readLocation(.fixed(active.document.version), position: .object).object.document, active.document)
        XCTAssertEqual(try reopened.readBacklinks(to: object), linked.document.relations)
        XCTAssertEqual(try reopened.readCollection(collection.reference.object), collection)
        guard case .blocked(let event) = try reopened.readBusinessHistory().undo else {
            return XCTFail("恢复应由明确恢复入口处理，业务撤销不得跨过生命周期")
        }
        XCTAssertEqual(event.kind, .recordRestore)
    }

    func testRecoveredOriginalRequestCannotReviveRecordOrLetAnOldEditMatchAgain() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let active = try seed(first, 0, "Same")
        let other = try seed(first, 1, "Same")
        let object = active.metadata.reference.object
        let stale = RecordPersistenceExamples.operation(.edit(try RecordPersistenceExamples.edit(active, title: "Stale")))
        let original = try lifecycle(active, true, at: 30)
        let tombstone = try RecordPersistenceExamples.output(second.commitRecord(original))
        XCTAssertEqual(try first.commitRecord(stale), .rejected(.expectedStateMismatch))
        XCTAssertNil(try first.resolveRecord(stale.reference))
        XCTAssertEqual(try first.readRecordTarget(.name("Same")), other)
        _ = try second.commitRecord(lifecycle(other, true, at: 31))
        XCTAssertThrowsError(try first.readRecycledRecordTarget(.name("Same"))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName)
        }
        let restore = try lifecycle(tombstone, false, at: 40)
        let current = try RecordPersistenceExamples.output(second.commitRecord(restore))
        XCTAssertEqual(try first.commitRecord(stale), .rejected(.expectedStateMismatch))
        let changed = try lifecycle(tombstone, false, at: 41)
        let altered = LocalRecordRequest(reference: restore.reference, mutation: changed.mutation)
        XCTAssertEqual(try first.commitRecord(altered), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try first.resolve(original.reference), .rejected(.requestIdentityMismatch))
        guard case .alreadyCommitted(let replay) = try first.commitRecord(original) else { return XCTFail("应返回历史回执") }
        XCTAssertEqual(replay.output, tombstone)
        XCTAssertEqual(try first.readRecord(object), current)
    }

    func testNewFixedReferenceKeepsAnIssuedVersionAcrossConcurrentEditButRejectsUnknownAndRecycledTargets() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let target = try seed(first, 0, "Fixed target")
        let source = try seed(first, 1, "Source")
        let existing = try link(first, source: source, target: .fixed(target.document.version))
        let other = try seed(first, 2, "Second source")
        let edit = try RecordPersistenceExamples.edit(target, title: target.metadata.title,
            edits: [.replaceText(target.document.blocks[0].id, "New target body")])
        let versionTwo = try RecordPersistenceExamples.output(second.commitRecord(RecordPersistenceExamples.operation(.edit(edit))))
        let stable = try link(first, source: other, target: .fixed(target.document.version))
        XCTAssertEqual(stable.document.relations.first?.target, .fixed(target.document.version))
        let unknown = ContentVersionRef(object: target.document.version.object, contentRevision: .fresh())
        let notIssued = try linkRequest(stable, .fixed(unknown))
        XCTAssertEqual(try first.commitRecord(notIssued), .rejected(.referenceUnavailable))
        XCTAssertNil(try first.resolveRecord(notIssued.reference))
        XCTAssertEqual(try second.readRecord(other.metadata.reference.object), stable)
        let rename = try RecordPersistenceExamples.edit(existing, title: "Renamed", modified: 25)
        let renamed = try RecordPersistenceExamples.output(first.commitRecord(RecordPersistenceExamples.operation(.edit(rename))))
        XCTAssertEqual(renamed.document, existing.document)
        _ = try second.commitRecord(lifecycle(versionTwo, true, at: 35))
        let unavailable = try seed(first, 3, "Source for unavailable target")
        let newCurrent = try linkRequest(unavailable, .current(target.metadata.reference.object))
        XCTAssertEqual(try first.commitRecord(newCurrent), .rejected(.referenceUnavailable))
        XCTAssertNil(try first.resolveRecord(newCurrent.reference))
        let oldFixed = try linkRequest(unavailable, .fixed(target.document.version))
        XCTAssertEqual(try first.commitRecord(oldFixed), .rejected(.referenceUnavailable))
        XCTAssertEqual(try second.readRecord(unavailable.metadata.reference.object), unavailable)
    }

    func testTagAndBacklinkProjectionHideTheRecycledSourceBeforePagination() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let target = try seed(store, 7, "Target")
        let source = try seed(store, 1, "Archived source")
        let other = try seed(store, 2, "Visible source")
        let targetID = target.metadata.reference.object
        let linked = try link(store, source: source, target: .current(targetID))
        let visible = try link(store, source: other, target: .current(targetID))
        let tag = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(191), revision: .fresh()), name: "Direct label")
        _ = try store.commitTag(.init(reference: RecordPersistenceExamples.request(targetID.library), mutation: .create(tag)))
        let edge = try assign(tag, to: linked, in: store)
        let otherEdge = try assign(tag, to: visible, in: store)
        XCTAssertEqual(Set(try store.readBacklinks(to: targetID)), Set(linked.document.relations + visible.document.relations))
        let tombstone = try RecordPersistenceExamples.output(store.commitRecord(lifecycle(linked, true, at: 30)))
        let archivedMember = TagMemberRef(object: linked.metadata.reference.object, kind: .record)
        let page = try store.tagMembers(tag.reference.object, limit: 1, after: nil)
        XCTAssertEqual(page.items.map(\.relationship), [otherEdge]); XCTAssertNil(page.next)
        XCTAssertNil(try store.readTaggedMember(tag.reference, member: archivedMember))
        XCTAssertEqual(try store.readBacklinks(to: targetID), visible.document.relations)
        _ = try store.commitRecord(lifecycle(tombstone, false, at: 40))
        XCTAssertEqual(try store.readTagMembership(tag.reference.object, member: archivedMember), edge)
        XCTAssertEqual(Set(try store.readBacklinks(to: targetID)), Set(linked.document.relations + visible.document.relations))
    }

    func testOCRBindingCannotWriteARecycledRecordAndHistoricalReplyCannotRestoreVisibility() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let initial = try OCRStoreExamples.seed(store, pages: 1)
        let result = try OCRExamples.result(initial.definition, ordinal: 0, text: "sample corrected text")
        let completed = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(initial, edit: .recordPage(ordinal: 0, result: result))))
        let first = try seed(store, 1, "Archived before append")
        let second = try seed(store, 2, "Archived after append")
        let held = try bindOCR(completed, record: first, in: store)
        let earlier = try bindOCR(held.job, record: second, in: store)
        let publication = try RecordPersistenceExamples.output(store.commitRecord(earlier.request))
        let recycle = try lifecycle(first, true, at: 30)
        XCTAssertEqual(try store.commitRecord(.init(reference: held.request.reference, mutation: recycle.mutation)),
            .rejected(.requestIdentityMismatch))
        _ = try store.commitRecord(recycle)
        XCTAssertEqual(try store.commitRecord(held.request), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolveRecord(held.request.reference))
        XCTAssertEqual(try store.readRecycledRecordTarget(.reference(first.metadata.reference.object)).document, first.document)
        _ = try store.commitRecord(lifecycle(publication, true, at: 35))
        XCTAssertEqual(try RecordPersistenceExamples.output(XCTUnwrap(store.resolveRecord(earlier.request.reference))), publication)
        XCTAssertNil(try store.readRecord(second.metadata.reference.object))
        XCTAssertEqual(try store.readRecycledRecordTarget(.reference(second.metadata.reference.object)).document, publication.document)
        XCTAssertEqual(publication.document.relations.map(\.target), [.fixed(initial.definition.pages[0].source)])
    }

    private func bindOCR(_ job: OCRJobSnapshot, record: RecordAggregateSnapshot, in store: TemporaryTaskStore)
        throws -> (job: OCRJobSnapshot, request: LocalRecordRequest) {
        let edits = try OCRRecordPreparation.appendEdits(job: job, owner: record.metadata.reference.object, sectionTitles: ["OCR source"])
        let request = RecordPersistenceExamples.operation(.edit(try RecordPersistenceExamples.edit(record, title: record.metadata.title, edits: edits)))
        let bound = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.record(request)))))
        return (bound, request)
    }

    private func assign(_ tag: LibraryTag, to record: RecordAggregateSnapshot, in store: TemporaryTaskStore) throws -> TagMembership {
        let member = TagMemberRef(object: record.metadata.reference.object, kind: .record)
        let edge = TagMembership(tag: tag.reference.object, member: member, id: .fresh(), revision: .fresh(), isLinked: true)
        let request = LocalTagRequest(reference: RecordPersistenceExamples.request(member.object.library),
            mutation: .membership(.init(tag: tag.reference, expectedRevision: nil, proposed: edge)))
        guard case .committed(let receipt) = try store.commitTag(request), receipt.output.membership == edge else {
            throw LibraryTagError.unavailable
        }
        return edge
    }

    private func seed(_ store: TemporaryTaskStore, _ index: Int, _ title: String, at: Double = 10) throws -> RecordAggregateSnapshot {
        let value = try RecordPersistenceExamples.snapshot(index, title: title, created: at)
        return try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.create(value))))
    }

    private func lifecycle(_ value: RecordAggregateSnapshot, _ recycled: Bool, at: Double) throws -> LocalRecordRequest {
        RecordPersistenceExamples.operation(.setRecycled(.init(expected: value.metadata.reference, newRevision: .fresh(),
            modifiedAt: try DomainExamples.instant(at), recycled: recycled, effectiveAt: try DomainExamples.instant(at))))
    }

    private func linkRequest(_ source: RecordAggregateSnapshot, _ target: ContentReference) throws -> LocalRecordRequest {
        let index = source.document.blocks.count + 4
        let block = try DocumentExamples.reference(index, occurrence: index, target: target, owner: source.metadata.reference.object)
        return RecordPersistenceExamples.operation(.edit(try RecordPersistenceExamples.edit(
            source, title: source.metadata.title, edits: [.insert(block, before: nil)])))
    }

    private func link(_ store: TemporaryTaskStore, source: RecordAggregateSnapshot,
                      target: ContentReference) throws -> RecordAggregateSnapshot {
        try RecordPersistenceExamples.output(store.commitRecord(linkRequest(source, target)))
    }

    private func collectionContaining(_ store: TemporaryTaskStore, _ record: ObjectRef) throws -> ManualCollectionSnapshot {
        let object = DomainExamples.numberedObject(81), at = try DomainExamples.instant(13)
        let value = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()), title: "Links",
            createdAt: at, modifiedAt: at, members: [.init(id: .fresh(), target: .record(record))])
        guard case .committed(let receipt) = try store.commitCollection(.init(
            reference: RecordPersistenceExamples.request(object.library), mutation: .create(value))) else {
            throw CollectionValidation.invalidMutation
        }
        return receipt.output
    }
}

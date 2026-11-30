import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class ResourceLifecycleTests: XCTestCase {
    func testAllVersionsAndSharedBytesSurviveRecycleRestoreAndReopenButOldHandleDoesNot() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        let (create, original) = try ResourceExamples.stage(first)
        let copy = try ResourceExamples.stage(first, index: 1)
        _ = try ResourceExamples.output(first.commitResource(create))
        _ = try ResourceExamples.output(first.commitResource(copy.0))
        XCTAssertEqual(copy.1.content.digest, original.content.digest)
        let existing = try edit(first, original)
        let object = original.metadata.reference.object, version = original.content.reference
        let old = try first.openResourceVersion(version)
        let recycle = try status(existing, recycled: true)
        let tombstone = try ResourceExamples.output(second.commitResource(recycle))
        XCTAssertNil(try first.readResource(object))
        XCTAssertEqual(try first.listResources(limit: 1).items, [copy.1])
        XCTAssertEqual(try first.listRecycledResources(limit: 1, after: nil).items, [tombstone])
        XCTAssertThrowsError(try first.openResource(.current(object)))
        XCTAssertThrowsError(try first.openResourceVersion(version))
        XCTAssertThrowsError(try old.source.read(offset: 0, maximumByteCount: 100))
        XCTAssertEqual(try first.openResource(.fixed(copy.1.content.reference)).bytes, Data("synthetic file".utf8))
        XCTAssertEqual(try first.inspectRecycledResource(tombstone.metadata.reference, version: version).bytes, Data("synthetic file".utf8))
        let name = try first.search(.init(query: .init(library: object.library, text: original.metadata.name)), cancellation: .init())
        XCTAssertNil(name.hit(for: object))
        let interim = try ResourceExamples.output(second.commitResource(status(tombstone, recycled: false)))
        XCTAssertThrowsError(try old.source.read(offset: 0, maximumByteCount: 100))
        XCTAssertEqual(try first.openResourceVersion(version).source.read(offset: 0, maximumByteCount: 100), Data("synthetic file".utf8))
        _ = try ResourceExamples.output(second.commitResource(status(interim, recycled: true)))
        try second.close(); try first.close()
        let later = try fixture.open(); defer { try? later.close() }
        let archived = try later.readRecycledResourceTarget(.reference(object))
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(later.resolveResource(recycle.reference))), tombstone)
        let restored = try ResourceExamples.output(later.commitResource(status(archived, recycled: false)))
        XCTAssertEqual(restored.content, existing.content)
        XCTAssertThrowsError(try later.inspectRecycledResource(archived.metadata.reference, version: version))
        XCTAssertEqual(try later.openResource(.fixed(version)).bytes, Data("synthetic file".utf8))
        XCTAssertEqual(try later.openResource(.current(object)).bytes, Data("independent latest".utf8))
    }

    func testOldEditAndForgedReusedRevisionCannotCrossARecycleRestoreCycle() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? second.close(); try? first.close() }
        let (create, original) = try ResourceExamples.stage(first)
        _ = try ResourceExamples.output(first.commitResource(create))
        let originalRef = original.metadata.reference
        let archive = try ResourceExamples.output(second.commitResource(status(original, recycled: true)))
        let restored = try ResourceExamples.output(second.commitResource(status(archive, recycled: false)))
        let priorEdit = try metadataEdit(original, newRevision: .fresh())
        XCTAssertEqual(try first.commitResource(priorEdit), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.commitResource(metadataEdit(restored, newRevision: originalRef.revision)), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try ResourceExamples.output(first.commitResource(create)), original)
        XCTAssertEqual(try first.readResource(originalRef.object), restored)
        XCTAssertNil(try first.resolveResource(priorEdit.reference))
    }

    func testPreparedImageCopyCannotFirstPublishAfterSourceRecycleButIndependentResultKeepsItsOwnAccess() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? second.close(); try? first.close() }
        let source = try ImageEditExamples.source(first)
        let old = try ImageEditExamples.input(source, index: 1), already = try ImageEditExamples.input(source, index: 2)
        let stage = try ImageEditExamples.prepared(first.prepareImageEdit(old, bytes: ImageEditExamples.Source()))
        _ = try ImageEditExamples.prepared(first.prepareImageEdit(already, bytes: ImageEditExamples.Source()))
        let result = try ResourceExamples.output(first.publishImageEdit(already.reference))
        let oldSource = try first.openImageEditOutput(old.reference)
        let independent = try first.openImageEditOutput(already.reference)
        let tombstone = try ResourceExamples.output(second.commitResource(status(source, recycled: true)))
        XCTAssertEqual(try first.readImageEdit(old.reference), stage)
        XCTAssertNil(try first.resolveImageEdit(old.reference))
        XCTAssertThrowsError(try oldSource.source.read(offset: 0, maximumByteCount: 128))
        XCTAssertEqual(try independent.source.read(offset: 0, maximumByteCount: 128), ImageEditExamples.Source().data)
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(first.resolveImageEdit(already.reference))), result)
        XCTAssertEqual(try first.publishImageEdit(old.reference), .rejected(.referenceUnavailable))
        let restored = try ResourceExamples.output(second.commitResource(status(tombstone, recycled: false)))
        XCTAssertEqual(try first.commitResource(stage.request), .rejected(.referenceUnavailable))
        XCTAssertNil(try first.readResource(old.target.metadata.reference.object))
        let fresh = try ImageEditExamples.input(restored, index: 3)
        _ = try ImageEditExamples.prepared(first.prepareImageEdit(fresh, bytes: ImageEditExamples.Source()))
        _ = try ResourceExamples.output(first.publishImageEdit(fresh.reference))
    }

    func testPersistedOCRKeepsHistoryButDoesNotReopenSourceQualificationWhenResourceIsRestored() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? second.close(); try? first.close() }
        let initial = try OCRStoreExamples.seed(first, pages: 1)
        let source = try XCTUnwrap(first.readResource(initial.definition.pages[0].source.object))
        let result = try OCRExamples.result(initial.definition, ordinal: 0, text: "Synthetic")
        let recognizedRequest = OCRStoreExamples.change(initial, edit: .recordPage(ordinal: 0, result: result))
        let recognized = try OCRStoreExamples.output(first.commitOCR(recognizedRequest))
        let record = try RecordPersistenceExamples.snapshot(811, title: "OCR result")
        let target = RecordPersistenceExamples.operation(.create(record))
        let binding = OCRStoreExamples.change(recognized, edit: .bindTarget(.record(target)))
        _ = try OCRStoreExamples.output(first.commitOCR(binding))
        let archived = try ResourceExamples.output(second.commitResource(status(source, recycled: true)))
        XCTAssertNotNil(try first.readOCRJob(initial.definition.reference))
        XCTAssertEqual(try first.commitRecord(target), .rejected(.referenceUnavailable))
        XCTAssertEqual(try OCRStoreExamples.output(XCTUnwrap(first.resolveOCR(recognizedRequest.reference))), recognized)
        _ = try ResourceExamples.output(second.commitResource(status(archived, recycled: false)))
        XCTAssertEqual(try first.commitRecord(target), .rejected(.referenceUnavailable))
        XCTAssertNil(try first.readRecord(record.metadata.reference.object))
        XCTAssertNil(try first.resolveRecord(target.reference))
    }

    func testExistingTagCollectionAndDocumentRelationsKeepTheirIdentityDuringRecycle() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store)
        _ = try ResourceExamples.output(store.commitResource(request))
        let object = original.metadata.reference.object, lookup = TagMemberRef(object: object, kind: .resource)
        let tag = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(192), revision: .fresh()), name: "Label")
        let edge = TagMembership(tag: tag.reference.object, member: lookup, id: .fresh(), revision: .fresh(), isLinked: true)
        _ = try store.commitTag(.init(reference: RecordPersistenceExamples.request(object.library), mutation: .create(tag)))
        _ = try store.commitTag(.init(reference: RecordPersistenceExamples.request(object.library),
            mutation: .membership(.init(tag: tag.reference, expectedRevision: nil, proposed: edge))))
        let collection = try createCollection(original, in: store)
        let record = try RecordPersistenceExamples.snapshot(921, title: "Retained reference")
        let block = try DocumentExamples.reference(4, occurrence: 2, target: .fixed(original.content.reference), owner: record.document.owner.object)
        let document = try ContentDocument(owner: record.document.owner, revision: record.document.revision, blocks: record.document.blocks + [block])
        let linked = try RecordAggregateSnapshot(metadata: record.metadata, document: document)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(linked)))
        let tombstone = try ResourceExamples.output(store.commitResource(status(original, recycled: true)))
        XCTAssertEqual(try store.readCollection(collection.reference.object)?.members, collection.members)
        XCTAssertEqual(try store.readRecord(record.document.owner.object)?.document.relations, document.relations)
        XCTAssertTrue(try store.tagMembers(tag.reference.object, limit: 1, after: nil).items.isEmpty)
        XCTAssertThrowsError(try store.readBacklinks(to: object))
        _ = try ResourceExamples.output(store.commitResource(status(tombstone, recycled: false)))
        XCTAssertEqual(try store.tagMembers(tag.reference.object, limit: 1, after: nil).items.first?.relationship, edge)
        XCTAssertEqual(try store.readBacklinks(to: object), document.relations)
    }

    func testCaptureWithoutAResourceInputRemainsAnIndependentOutputAfterPublication() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let input = try CaptureExamples.input(), prepared = try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: CaptureExamples.Source()))
        let staged = try store.openCapturedImport(prepared.reference)
        let published = try ResourceExamples.output(store.publishCapturedImport(prepared.reference))
        let recycled = try ResourceExamples.output(store.commitResource(status(published, recycled: true)))
        XCTAssertThrowsError(try staged.source.read(offset: 0, maximumByteCount: 1))
        XCTAssertThrowsError(try store.openCapturedImport(prepared.reference))
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(store.resolveCapturedImport(prepared.reference))), published)
        _ = try ResourceExamples.output(store.commitResource(status(recycled, recycled: false)))
        XCTAssertNoThrow(try store.openCapturedImport(prepared.reference).source.read(offset: 0, maximumByteCount: 1))
        XCTAssertThrowsError(try staged.source.read(offset: 0, maximumByteCount: 1))
    }

    private func createCollection(_ target: ResourceSnapshot, in store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        let object = DomainExamples.numberedObject(922), at = try DomainExamples.instant(13)
        let value = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()), title: "Links",
            createdAt: at, modifiedAt: at, members: [.init(id: .fresh(), target: .resource(.fixed(target.content.reference)))])
        guard case .committed(let receipt) = try store.commitCollection(.init(
            reference: RecordPersistenceExamples.request(object.library), mutation: .create(value))) else {
            throw CollectionValidation.invalidMutation
        }
        return receipt.output
    }

    private func edit(_ store: TemporaryTaskStore, _ original: ResourceSnapshot) throws -> ResourceSnapshot {
        let object = original.metadata.reference.object, request = RecordPersistenceExamples.request(object.library)
        let content = try store.stageResource(.init(request: request, version: .init(object: object, contentRevision: .fresh()),
            filename: "latest.pdf", mediaType: "application/pdf", data: Data("independent latest".utf8)))
        let metadata = try updatedMetadata(original, revision: .fresh())
        return try ResourceExamples.output(store.commitResource(.init(reference: request,
            mutation: .edit(.init(metadata: metadata, expectedRevision: original.metadata.reference.revision, content: content)))))
    }

    private func metadataEdit(_ value: ResourceSnapshot, newRevision: ObjectRevision) throws -> LocalResourceRequest {
        let request = RecordPersistenceExamples.request(value.metadata.reference.object.library)
        return try .init(reference: request, mutation: .edit(.init(metadata: updatedMetadata(value, revision: newRevision),
            expectedRevision: value.metadata.reference.revision, content: value.content)))
    }

    private func updatedMetadata(_ value: ResourceSnapshot, revision: ObjectRevision) throws -> ResourceMetadata {
        try .init(reference: .init(object: value.metadata.reference.object, revision: revision),
            name: value.metadata.name, notes: "changed notes", createdAt: value.metadata.createdAt,
            modifiedAt: DomainExamples.instant(20), lifecycleRevision: value.metadata.lifecycleRevision)
    }

    private func status(_ value: ResourceSnapshot, recycled: Bool) throws -> LocalResourceRequest {
        let object = value.metadata.reference.object
        return .init(reference: RecordPersistenceExamples.request(object.library), mutation: .setRecycled(
            .init(expected: value.metadata.reference, newRevision: .fresh(), modifiedAt: value.metadata.modifiedAt, recycled: recycled,
                effectiveAt: value.metadata.modifiedAt)))
    }
}

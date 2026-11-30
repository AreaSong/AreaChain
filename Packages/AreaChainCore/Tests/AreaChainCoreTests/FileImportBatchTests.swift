import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import GRDB
import TaskStoreCoding
@testable import LocalData
import XCTest

final class FileImportBatchTests: XCTestCase {
    private func member(_ index: Int, bytes: Data) throws -> FileImportMember {
        let object = DomainExamples.numberedObject(150_000 + index), time = try DomainExamples.instant(20)
        let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()),
            filename: "file-\(index).bin", mediaType: "application/octet-stream", byteCount: bytes.count,
            digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: content.filename,
            createdAt: time, modifiedAt: time)
        return try .init(id: UUID(), source: .init(relativePath: "synthetic/file-\(index)", identity: "1:2:\(bytes.count):3:4:5:6"),
            request: .init(reference: RecordPersistenceExamples.request(object.library), mutation: .create(.init(metadata: metadata, content: content))))
    }
    private func input(_ members: [FileImportMember]) throws -> FileImportBatchInput {
        try .init(reference: .init(library: DomainExamples.scope.library, batch: UUID()), capturedAt: DomainExamples.instant(20), members: members)
    }
    private func prepared(_ result: FileImportBatchPreparation) throws -> FileImportBatchSnapshot {
        guard case .prepared(let value) = result else { throw TaskPersistenceError.unavailable }; return value
    }
    func testOrderedPartialSuccessPreservesOriginalRequestsAcrossNormalReopen() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), a = Data("first managed bytes".utf8), b = Data("second managed bytes".utf8)
        let first = try member(0, bytes: a), second = try member(1, bytes: b), batch = try input([first, second])
        XCTAssertEqual(try prepared(store.prepareFileImportBatch(batch)).input, batch)
        XCTAssertEqual(try store.prepareFileImportMember(batch.reference, member: second.id, source: nil), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.commitResource(second.request), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.prepareFileImportMember(batch.reference, member: first.id, source: ResourceMemorySource(a)), .ready(first.request))
        _ = try ResourceExamples.output(store.publishFileImportMember(batch.reference, member: first.id))
        XCTAssertThrowsError(try store.prepareFileImportMember(batch.reference, member: second.id, source: CaptureExamples.Source(poison: true)))
        XCTAssertEqual(try store.listResources(limit: 10).items.count, 1)
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let restored = try XCTUnwrap(reopened.readFileImportBatch(batch.reference))
        XCTAssertEqual(restored.input, batch); XCTAssertNotNil(restored.items[0].outcome); XCTAssertNil(restored.items[1].outcome)
        let poison = CaptureExamples.Source(poison: true)
        guard case .published = try reopened.prepareFileImportMember(batch.reference, member: first.id, source: poison) else { return XCTFail("已成功成员不可重读") }
        XCTAssertEqual(poison.reads, 0)
        XCTAssertEqual(try reopened.prepareFileImportMember(batch.reference, member: second.id, source: ResourceMemorySource(b)), .ready(second.request))
        _ = try ResourceExamples.output(reopened.publishFileImportMember(batch.reference, member: second.id))
        XCTAssertEqual(try reopened.openResource(.fixed(first.resource.content.reference)).bytes, a)
        XCTAssertEqual(try reopened.openResource(.fixed(second.resource.content.reference)).bytes, b)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 2)
        XCTAssertTrue(try reopened.listCollections(limit: 10).items.isEmpty)
        XCTAssertNil(try reopened.readFileImportBatch(batch.reference)?.collection)
    }
    func testLostStageAndPublishRepliesRecoverWithoutReadingReplacementAndEmptyFilesRemainResources() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), first = try member(2, bytes: Data()), second = try member(3, bytes: Data())
        let batch = try input([first, second]); _ = try prepared(store.prepareFileImportBatch(batch))
        _ = try store.prepareFileImportMember(batch.reference, member: first.id, source: ResourceMemorySource(Data()))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let poison = CaptureExamples.Source(poison: true)
        XCTAssertEqual(try reopened.prepareFileImportMember(batch.reference, member: first.id, source: poison), .ready(first.request))
        XCTAssertEqual(poison.reads, 0)
        _ = try reopened.publishFileImportMember(batch.reference, member: first.id)
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(reopened.resolveFileImportMember(batch.reference, member: first.id))), first.resource)
        _ = try reopened.prepareFileImportMember(batch.reference, member: second.id, source: ResourceMemorySource(Data()))
        _ = try reopened.publishFileImportMember(batch.reference, member: second.id)
        XCTAssertEqual(try reopened.openResource(.fixed(first.resource.content.reference)).bytes, Data())
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: ResourceExamples.bytesRoot(fixture).path)
            .filter { $0.hasPrefix("blob-") }.count, 1)
    }
}

extension FileImportBatchTests {
    func testCombinedBatchReservesIdentityAndCannotPublishCollectionBeforeBothOriginalChildren() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let data = Data("Same independent bytes".utf8)
        let first = try member(111, bytes: data), second = try member(112, bytes: data)
        let batch = try combined([second, first], mode: .fixed)
        let request = try XCTUnwrap(batch.collectionRequest), object = request.mutation.target
        XCTAssertEqual(try prepared(store.prepareFileImportBatch(batch)).input, batch)
        XCTAssertEqual(try store.commitCollection(request), .rejected(.expectedStateMismatch))
        let alternateID = LocalCollectionRequest(reference: RecordPersistenceExamples.request(object.library), mutation: request.mutation)
        XCTAssertEqual(try store.commitCollection(alternateID), .rejected(.requestIdentityMismatch))
        let different = try XCTUnwrap(combined([second, first], mode: .current, index: 102).collectionRequest)
        XCTAssertEqual(try store.commitCollection(.init(reference: request.reference, mutation: different.mutation)), .rejected(.requestIdentityMismatch))
        let task = try TaskAggregateExamples.snapshot()
        XCTAssertEqual(try store.commit(.init(reference: request.reference, mutation: .create(task))), .rejected(.requestIdentityMismatch))
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object)))
        XCTAssertThrowsError(try store.stageResource(.init(request: RecordPersistenceExamples.request(object.library),
            version: .init(object: object, contentRevision: .fresh()), filename: "wrong.bin", mediaType: "application/octet-stream", data: data)))
        XCTAssertEqual(try store.commitResource(.init(reference: request.reference, mutation: second.request.mutation)),
            .rejected(.requestIdentityMismatch))
        try publish(second, data, batch: batch.reference, store: store)
        XCTAssertEqual(try store.publishFileImportCollection(batch.reference), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.readCollection(object))
        try store.close()

        let reopened = try fixture.open(); defer { try? reopened.close() }
        let partial = try XCTUnwrap(reopened.readFileImportBatch(batch.reference))
        XCTAssertEqual(partial.input, batch)
        XCTAssertNil(partial.collection)
        let unusedSource = CaptureExamples.Source(poison: true)
        guard case .published = try reopened.prepareFileImportMember(batch.reference, member: second.id, source: unusedSource) else {
            return XCTFail("已发布资源应只核原回执")
        }
        XCTAssertEqual(unusedSource.reads, 0)
        try publish(first, data, batch: batch.reference, store: reopened)
        guard case .committed(let receipt) = try reopened.publishFileImportCollection(batch.reference) else {
            return XCTFail("全部原成员发布后应成功建集合")
        }
        XCTAssertEqual(receipt.request, request.reference)
        XCTAssertEqual(receipt.output.members.map(\.target), [.resource(.fixed(second.resource.content.reference)),
                                                               .resource(.fixed(first.resource.content.reference))])
        let complete = try XCTUnwrap(reopened.readFileImportBatch(batch.reference)?.collection)
        XCTAssertEqual(complete.result.request, request)
        XCTAssertEqual(complete.current, receipt.output)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: ResourceExamples.bytesRoot(fixture).path)
            .filter { $0.hasPrefix("blob-") }.count, 1)
    }

    func testFailedCollectionTransactionKeepsResourcesAndHistoricalRetryNeverUndoesRenameOrTrash() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let bytes = Data([4]), member = try member(113, bytes: bytes), batch = try combined([member], mode: .current)
        let request = try XCTUnwrap(batch.collectionRequest)
        _ = try prepared(store.prepareFileImportBatch(batch))
        try publish(member, bytes, batch: batch.reference, store: store)
        try store.queue.write { try $0.execute(sql: """
            CREATE TEMP TRIGGER fail_collection BEFORE INSERT ON collections
            BEGIN SELECT RAISE(ABORT, 'synthetic final failure'); END
            """) }
        XCTAssertThrowsError(try store.publishFileImportCollection(batch.reference))
        XCTAssertNil(try store.readCollection(request.mutation.target))
        XCTAssertNil(try store.readCollectionResult(request.reference))
        XCTAssertEqual(try store.readResource(member.resource.metadata.reference.object), member.resource)
        try store.queue.write { try $0.execute(sql: "DROP TRIGGER fail_collection") }
        guard case .committed(let original) = try store.publishFileImportCollection(batch.reference) else {
            return XCTFail("应继续原集合请求")
        }
        let output = original.output
        XCTAssertEqual(output.members.map(\.target), [.resource(.current(member.resource.metadata.reference.object))])
        let renamed = try ManualCollectionSnapshot(reference: .init(object: output.reference.object, revision: .fresh()),
            title: "Later name", createdAt: output.createdAt, modifiedAt: output.modifiedAt, members: output.members)
        _ = try store.commitCollection(.init(reference: RecordPersistenceExamples.request(output.reference.object.library),
            mutation: .replace(renamed, expectedRevision: output.reference.revision)))
        XCTAssertEqual(try store.publishFileImportCollection(batch.reference), .alreadyCommitted(original))
        XCTAssertEqual(try store.readFileImportBatch(batch.reference)?.collection?.current, renamed)
        let deletion = CollectionDeletion(object: renamed.reference.object, expectedRevision: renamed.reference.revision,
            newRevision: .fresh(), modifiedAt: renamed.modifiedAt, effectiveAt: renamed.modifiedAt)
        _ = try store.commitCollection(.init(reference: RecordPersistenceExamples.request(output.reference.object.library), mutation: .delete(deletion)))
        XCTAssertEqual(try store.publishFileImportCollection(batch.reference), .alreadyCommitted(original))
        let tombstone = try XCTUnwrap(store.readFileImportBatch(batch.reference)?.collection)
        XCTAssertEqual(tombstone.result.output, output)
        XCTAssertTrue(tombstone.current.isDeleted)
        XCTAssertEqual(tombstone.current.title, "Later name")
        XCTAssertTrue(try store.listCollections(limit: 10).items.isEmpty)
    }

    func testBatchWithoutCollectionRetainsItsOriginalWireEncoding() throws {
        struct OldMember: Encodable { let id: String; let path: String; let identity: String; let request: Data }
        struct OldBatch: Encodable {
            let library: String; let batch: String; let observation: String; let capturedAt: Double; let members: [OldMember]
        }
        let members = try [member(114, bytes: Data([1])), member(115, bytes: Data())]
        let batch = try input(members)
        let old = try OldBatch(library: batch.reference.library.rawValue.uuidString, batch: batch.reference.batch.uuidString,
            observation: batch.observation.uuidString, capturedAt: batch.capturedAt.value.timeIntervalSinceReferenceDate, members: members.map {
                try OldMember(id: $0.id.uuidString, path: $0.source.relativePath, identity: $0.source.identity,
                    request: ResourceSnapshotCoding.encode($0.request))
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        XCTAssertEqual(try FileImportBatchCoding.encode(batch), try encoder.encode(old))
        XCTAssertEqual(try FileImportBatchCoding.input(from: encoder.encode(old)), batch)
    }

    private func combined(_ members: [FileImportMember], mode: FileImportCollectionMode, index: Int = 100) throws -> FileImportBatchInput {
        let ref = FileImportBatchRef(library: DomainExamples.scope.library, batch: UUID())
        let object = DomainExamples.numberedObject(160_000 + index), now = try DomainExamples.instant(30)
        let values = members.map { member -> CollectionMember in
            let version = member.resource.content.reference
            return .init(id: .fresh(), target: .resource(mode == .current ? .current(version.object) : .fixed(version)))
        }
        let expected = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()),
            title: "Frozen import", createdAt: now, modifiedAt: now, members: values)
        let request = LocalCollectionRequest(reference: RecordPersistenceExamples.request(ref.library), mutation: .create(expected))
        return try .init(reference: ref, capturedAt: now, members: members, collectionRequest: request)
    }

    private func publish(_ member: FileImportMember, _ bytes: Data, batch: FileImportBatchRef, store: TemporaryTaskStore) throws {
        let result = try store.prepareFileImportMember(batch, member: member.id, source: ResourceMemorySource(bytes))
        XCTAssertEqual(result, .ready(member.request))
        _ = try ResourceExamples.output(store.publishFileImportMember(batch, member: member.id))
    }
}

private struct ResourceMemorySource: ResourceByteSource {
    let data: Data
    init(_ data: Data) { self.data = data }
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw ResourceValidation.invalidVersion }
        return data.subdata(in: offset..<min(data.count, offset + maximumByteCount))
    }
}

extension FileImportBatchTests {
    func testRejectedFirstStageCannotPoisonFrozenRequestAndCorrectSourceStillPublishes() throws {
        for direct in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let bytes = Data("original frozen file bytes".utf8), member = try member(direct ? 5 : 4, bytes: bytes), batch = try input([member])
            _ = try prepared(store.prepareFileImportBatch(batch))
            if direct {
                XCTAssertThrowsError(try store.stageResource(.init(request: member.request.reference, version: member.resource.content.reference,
                    filename: "changed.bin", mediaType: "image/png", data: bytes)))
                XCTAssertThrowsError(try store.stageResource(.init(request: member.request.reference, version: member.resource.content.reference,
                    filename: member.resource.content.filename, mediaType: member.resource.content.mediaType, data: Data("wrong bytes".utf8))))
            } else {
                XCTAssertThrowsError(try store.prepareFileImportMember(batch.reference, member: member.id, source: ResourceMemorySource(Data("wrong bytes".utf8))))
            }
            XCTAssertNil(try store.resolveFileImportMember(batch.reference, member: member.id))
            XCTAssertEqual(try store.prepareFileImportMember(batch.reference, member: member.id, source: ResourceMemorySource(bytes)), .ready(member.request))
            _ = try store.publishFileImportMember(batch.reference, member: member.id)
            XCTAssertEqual(try store.openResource(.fixed(member.resource.content.reference)).bytes, bytes)
        }
    }
}

extension FileImportBatchTests {
    func testExistingUnboundStageMustMatchBeforeBatchBindingAndCompatibleStageRecovers() throws {
        for compatible in [true, false] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let bytes = Data("frozen pre-stage source".utf8), member = try member(compatible ? 6 : 7, bytes: bytes), batch = try input([member])
            _ = try store.stageResource(.init(request: member.request.reference, version: member.resource.content.reference,
                filename: member.resource.content.filename, mediaType: member.resource.content.mediaType,
                data: compatible ? bytes : Data("different pre-stage bytes".utf8)))
            if !compatible {
                XCTAssertEqual(try store.prepareFileImportBatch(batch), .rejected(.requestIdentityMismatch))
                XCTAssertNil(try store.readFileImportBatch(batch.reference)); continue
            }
            _ = try prepared(store.prepareFileImportBatch(batch))
            let poison = CaptureExamples.Source(poison: true)
            XCTAssertEqual(try store.prepareFileImportMember(batch.reference, member: member.id, source: poison), .ready(member.request))
            XCTAssertEqual(poison.reads, 0)
            _ = try store.publishFileImportMember(batch.reference, member: member.id)
            XCTAssertEqual(try store.openResource(.fixed(member.resource.content.reference)).bytes, bytes)
        }
    }
}

extension FileImportBatchTests {
    func testPendingChildCannotStageOutOfOrderOrBeClaimedByOtherKindsAndTargets() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let bytes = Data("ordered resource".utf8), first = try member(8, bytes: bytes), second = try member(9, bytes: bytes), batch = try input([first, second])
        _ = try prepared(store.prepareFileImportBatch(batch))
        XCTAssertThrowsError(try store.stageResource(.init(request: second.request.reference, version: second.resource.content.reference,
            filename: second.resource.content.filename, mediaType: second.resource.content.mediaType, data: bytes)))
        let task = try TaskAggregateExamples.snapshot()
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(task), reference: first.request.reference)), .rejected(.requestIdentityMismatch))
        let target = first.resource.metadata.reference.object
        XCTAssertThrowsError(try store.createTask(DomainExamples.definition(object: target), occurrence: DomainExamples.occurrence(object: target)))
        XCTAssertEqual(try store.prepareFileImportMember(batch.reference, member: first.id, source: ResourceMemorySource(bytes)), .ready(first.request))
    }
    func testCanonicalBatchHeaderAndIndexCannotHideConflictingOtherPurposeTarget() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let capture = try CaptureExamples.input(index: 30)
        _ = try store.prepareCapturedImport(capture, bytes: CaptureExamples.Source())
        let original = try member(10, bytes: Data("batch".utf8)), batch = try input([original])
        _ = try prepared(store.prepareFileImportBatch(batch))
        let replacementContent = try ResourceContentVersion(reference: capture.version, filename: original.resource.content.filename,
            mediaType: original.resource.content.mediaType, byteCount: original.resource.content.byteCount, digest: original.resource.content.digest)
        let replacement = try FileImportMember(id: original.id, source: original.source,
            request: .init(reference: original.request.reference, mutation: .create(.init(metadata: capture.metadata, content: replacementContent))))
        let corrupted = try FileImportBatchInput(reference: batch.reference, capturedAt: batch.capturedAt,
            members: [replacement], observation: batch.observation)
        try store.queue.write { db in
            try db.execute(sql: "UPDATE file_import_batches SET input=?", arguments: [try FileImportBatchCoding.encode(corrupted)])
            try db.execute(sql: "UPDATE file_import_members SET object=?,version=?",
                arguments: [capture.version.object.object.rawValue.uuidString, capture.version.contentRevision.rawValue.uuidString])
        }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try store.readFileImportBatch(batch.reference))
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        try store.close()
        let closed = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open())
        XCTAssertEqual(try CandidateFileBytes(fixture.url), closed)
    }
}

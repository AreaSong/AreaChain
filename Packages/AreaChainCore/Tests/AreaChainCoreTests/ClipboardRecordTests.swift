import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class ClipboardRecordTests: XCTestCase {
    private let text = "  第一行 English\n\n/image save --format png\n# literal **Markdown** e\u{301}  \n"
    private func input(index: Int = 0, observation: UUID = UUID(), reference: CommitRequestRef? = nil) throws -> ClipboardRecordInput {
        let object = DomainExamples.numberedObject(91_000 + index), bytes = Data(text.utf8), time = try DomainExamples.instant(20)
        let owner = DocumentOwner(object: object, kind: .record)
        let document = try ContentDocument(owner: owner, revision: .fresh(), blocks: [.init(id: .fresh(), content: .paragraph(text))])
        let metadata = try RecordMetadata(reference: .init(object: object, revision: .fresh()), title: "Literal text",
            day: .init(year: 2026, month: 11, day: 15), createdAt: time, modifiedAt: time)
        return try .init(observation: .init(id: observation, capturedAt: time, representation: "public.utf8-plain-text", byteCount: bytes.count,
            digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()), sourceBytes: bytes,
            request: .init(reference: reference ?? RecordPersistenceExamples.request(object.library),
                mutation: .create(.init(metadata: metadata, document: document))))
    }
    private func prepared(_ value: ClipboardRecordPreparation) throws -> ClipboardRecordSnapshot {
        guard case .prepared(let output) = value else { throw TaskPersistenceError.unavailable }; return output
    }
    func testOriginalUTF8AndCompleteRecordRequestSurvivePrepareCloseReopenPublicationAndReplay() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), original = try input()
        let durable = try prepared(store.prepareClipboardRecord(original))
        XCTAssertEqual(durable.input, original); XCTAssertNil(durable.publication)
        XCTAssertNil(try store.readRecord(original.record.metadata.reference.object))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try prepared(reopened.prepareClipboardRecord(original)), durable)
        XCTAssertNil(try reopened.resolveClipboardRecord(original.reference))
        let published = try RecordPersistenceExamples.output(reopened.publishClipboardRecord(original.reference))
        XCTAssertEqual(published, original.record)
        XCTAssertEqual(try RecordPersistenceExamples.output(XCTUnwrap(reopened.resolveClipboardRecord(original.reference))), published)
        XCTAssertEqual(try RecordPersistenceExamples.output(reopened.publishClipboardRecord(original.reference)), published)
        let row = try XCTUnwrap(reopened.readClipboardRecord(original.reference))
        XCTAssertEqual(row.input.sourceBytes, Data(text.utf8)); XCTAssertEqual(row.input.request, original.request)
        guard case .paragraph(let body) = published.document.blocks[0].content else { return XCTFail("Expected literal paragraph") }
        XCTAssertTrue(body.utf8.elementsEqual(text.utf8))
        XCTAssertEqual(try reopened.listRecords(limit: 10, after: nil).items.count, 1)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 0)
    }
    func testOneObservationCanBeExplicitlySavedTwiceAsIndependentRealRecordsWithoutResources() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let observation = UUID(), first = try input(observation: observation), second = try input(index: 1, observation: observation)
        for value in [first, second] {
            _ = try prepared(store.prepareClipboardRecord(value))
            let published = try RecordPersistenceExamples.output(store.publishClipboardRecord(value.reference))
            XCTAssertEqual(published, value.record)
            XCTAssertEqual(try store.readRecord(value.record.metadata.reference.object)?.document, value.record.document)
        }
        XCTAssertEqual(try store.listRecords(limit: 10, after: nil).items.count, 2)
        XCTAssertEqual(try store.listResources(limit: 10).items.count, 0)
        XCTAssertEqual(try store.listClipboardRecords(limit: 1).items.count, 1)
    }
    func testPreparedIdentityAndObjectRejectCompetingKindsAndDifferentPayload() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try input(), other = try input(index: 1, reference: original.reference)
        _ = try prepared(store.prepareClipboardRecord(original))
        XCTAssertEqual(try store.prepareClipboardRecord(other), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitRecord(other.request), .rejected(.requestIdentityMismatch))
        let unrelated = try RecordPersistenceExamples.snapshot(87)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(unrelated)))
        let audits = store.recordWriteAuditCounts
        let rival = LocalRecordRequest(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), mutation: original.request.mutation)
        XCTAssertEqual(try store.commitRecord(rival), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(store.recordWriteAuditCounts.full, audits.full + 2)
        XCTAssertEqual(store.recordWriteAuditCounts.reusedBefore, audits.reusedBefore)
        XCTAssertEqual(store.recordWriteAuditCounts.verifiedAfter, audits.verifiedAfter)
        XCTAssertEqual(try store.resolveResource(original.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveCapturedImport(original.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveImageEdit(original.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try RecordPersistenceExamples.output(store.publishClipboardRecord(original.reference)), original.record)
    }
    func testPrepareTriggerFailureDoesNotClaimDurabilityAndCorruptHeaderRejectsAdmission() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), original = try input()
        try fixture.sql("CREATE TRIGGER fail_text BEFORE INSERT ON clipboard_records BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try store.prepareClipboardRecord(original))
        XCTAssertNil(try store.readClipboardRecord(original.reference)); XCTAssertNil(try store.readRecord(original.record.metadata.reference.object))
        try fixture.sql("DROP TRIGGER fail_text")
        _ = try prepared(store.prepareClipboardRecord(original))
        _ = try store.publishClipboardRecord(original.reference)
        try fixture.sql("DELETE FROM requests")
        XCTAssertThrowsError(try store.readClipboardRecord(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        try store.close()
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
    }
    func testEarlierResourceStageCannotConsumeARequestReservedByTheCompleteRecordBinding() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try input(), object = DomainExamples.numberedObject(92_000), time = try DomainExamples.instant(20)
        let version = try store.stageResource(.init(request: original.reference, version: .init(object: object, contentRevision: .fresh()),
            filename: "earlier-stage.bin", mediaType: "application/octet-stream", data: Data("unpublished rival bytes".utf8)))
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Rival", createdAt: time, modifiedAt: time)
        let durable = try prepared(store.prepareClipboardRecord(original))
        let rival = try LocalResourceRequest(reference: original.reference, mutation: .create(.init(metadata: metadata, content: version)))
        XCTAssertEqual(try store.commitResource(rival), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readClipboardRecord(original.reference), durable); XCTAssertNil(try store.readResource(object))
        XCTAssertEqual(try RecordPersistenceExamples.output(store.publishClipboardRecord(original.reference)), original.record)
    }
    func testPreparedRecordTargetRejectsPrimitiveTaskOnTheUnexposedAuditedConnection() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try input(), durable = try prepared(store.prepareClipboardRecord(original))
        XCTAssertFalse(store.auditSnapshot.connectionExposed); XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        let object = original.record.metadata.reference.object
        let definition = try DomainExamples.definition(object: object), occurrence = try DomainExamples.occurrence(object: object)
        XCTAssertThrowsError(try store.createTask(definition, occurrence: occurrence)) { XCTAssertEqual($0 as? TaskPersistenceError, .duplicateIdentity) }
        XCTAssertEqual(try store.readClipboardRecord(original.reference), durable)
        XCTAssertEqual(try RecordPersistenceExamples.output(store.publishClipboardRecord(original.reference)), original.record)
    }
    func testPreparedRecordTargetRejectsOtherTaskAndResourceCreatesBeforeTheyAlterItsBinding() throws {
        for task in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(), original = try input(); defer { try? store.close() }
            let durable = try prepared(store.prepareClipboardRecord(original)), object = original.record.metadata.reference.object
            if task {
                let value = try TaskAggregateSnapshot(definition: DomainExamples.definition(object: object),
                    occurrence: DomainExamples.occurrence(object: object),
                    document: .init(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: []))
                let warm = try TaskAggregateExamples.snapshot(88)
                _ = try store.commit(TaskAggregateExamples.request(.create(warm)))
                let audit = store.taskCreationAuditCounts
                XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(value))), .rejected(.expectedStateMismatch))
                XCTAssertEqual(store.taskCreationAuditCounts.reusedBefore, audit.reusedBefore)
                XCTAssertEqual(store.taskCreationAuditCounts.full, audit.full + 1)
            } else {
                let request = RecordPersistenceExamples.request(object.library)
                let version = try store.stageResource(.init(request: request, version: .init(object: object, contentRevision: .fresh()),
                    filename: "rival.bin", mediaType: "application/octet-stream", data: Data("rival".utf8)))
                let time = try DomainExamples.instant(20)
                let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Rival", createdAt: time, modifiedAt: time)
                let operation = try LocalResourceRequest(reference: request, mutation: .create(.init(metadata: metadata, content: version)))
                XCTAssertEqual(try store.commitResource(operation), .rejected(.expectedStateMismatch))
            }
            XCTAssertEqual(try store.readClipboardRecord(original.reference), durable)
            XCTAssertEqual(try RecordPersistenceExamples.output(store.publishClipboardRecord(original.reference)), original.record)
        }
    }
    func testClipboardRecordAndSharedResourcePreparationReserveANewRootInBothOrders() throws {
        for recordFirst in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(), original = try input(); defer { try? store.close() }
            let base = try CaptureExamples.input(), object = original.record.metadata.reference.object, time = try DomainExamples.instant(20)
            let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Capture", createdAt: time, modifiedAt: time)
            let capture = try CapturedImportInput(reference: base.reference, metadata: metadata,
                version: .init(object: object, contentRevision: .fresh()), filename: base.filename, mediaType: base.mediaType, capture: base.capture)
            if recordFirst {
                let durable = try prepared(store.prepareClipboardRecord(original)), poison = CaptureExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareCapturedImport(capture, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0); XCTAssertEqual(try store.readClipboardRecord(original.reference), durable)
                XCTAssertEqual(try RecordPersistenceExamples.output(store.publishClipboardRecord(original.reference)), original.record)
            } else {
                let durable = try CaptureExamples.prepared(store.prepareCapturedImport(capture, bytes: CaptureExamples.Source()))
                XCTAssertEqual(try store.prepareClipboardRecord(original), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(try store.readCapturedImport(capture.reference), durable)
                XCTAssertEqual(try ResourceExamples.output(store.publishCapturedImport(capture.reference)).metadata, capture.metadata)
            }
        }
    }
    func testExactSchemaNineMainWALAndManagedResourceBytesAreRejectedWithoutMigrationOrMutation() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration); defer { try? legacy.close() }
        let bytes = Data("own schema9 resource bytes".utf8), object = DomainExamples.numberedObject(93_000), time = try DomainExamples.instant(20)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()), filename: "original.bin",
            mediaType: "application/octet-stream", byteCount: bytes.count, digest: digest)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Original schema9", createdAt: time, modifiedAt: time)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        let request = try LocalResourceRequest(reference: RecordPersistenceExamples.request(object.library), mutation: .create(snapshot))
        try legacy.write { db in
            for sql in LegacyClipboardRecordSchema.version9 { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=9")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,9)", arguments: [object.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'resource')",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO resources(library,object,revision,current_revision,created_at,payload) VALUES (?,?,?,?,?,?)",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, metadata.reference.revision.rawValue.uuidString,
                    content.reference.contentRevision.rawValue.uuidString, time.value.timeIntervalSinceReferenceDate,
                    try ResourceSnapshotCoding.encode(metadata)])
            try db.execute(sql: "INSERT INTO resource_versions(library,object,revision,digest,byte_count,payload) VALUES (?,?,?,?,?,?)",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, content.reference.contentRevision.rawValue.uuidString,
                    digest, bytes.count, try ResourceSnapshotCoding.encode(content)])
            try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'resource',?,NULL,?,?)",
                arguments: [object.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString, request.reference.request.rawValue.uuidString,
                    try ResourceSnapshotCoding.encode(request), try ResourceSnapshotCoding.encode(snapshot), UUID().uuidString])
        }
        let byteRoot = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: byteRoot, withIntermediateDirectories: false)
        let original = ResourceExamples.blob(fixture, content); try bytes.write(to: original)
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(try XCTUnwrap(before.wal).count, 0)
        let schemaBefore = try legacy.read { try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE type='table' ORDER BY name") }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before); XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: byteRoot.path), [original.lastPathComponent])
        let schemaAfter = try legacy.read { try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE type='table' ORDER BY name") }
        XCTAssertEqual(schemaAfter, schemaBefore)
        XCTAssertEqual(try legacy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }, 9)
    }
}

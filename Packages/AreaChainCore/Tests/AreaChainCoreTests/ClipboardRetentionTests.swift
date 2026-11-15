import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class ClipboardRetentionTests: XCTestCase {
    private let bytes = Data("observed immutable representation".utf8)
    private func input(observation: UUID = UUID(), index: Int = 0, reference: CommitRequestRef? = nil) throws -> ClipboardRetentionInput {
        let object = DomainExamples.numberedObject(80_000 + index), time = try DomainExamples.instant(20)
        return try .init(reference: reference ?? RecordPersistenceExamples.request(object.library),
            observation: .init(id: observation, capturedAt: time, representation: "public.png", byteCount: bytes.count,
                digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()),
            metadata: .init(reference: .init(object: object, revision: .fresh()), name: "Preserved", createdAt: time, modifiedAt: time),
            version: .init(object: object, contentRevision: .fresh()), filename: "history.png", mediaType: "image/png")
    }
    private func prepared(_ result: ClipboardRetentionPreparation) throws -> ClipboardRetentionSnapshot {
        guard case .prepared(let value) = result else { throw TaskPersistenceError.unavailable }; return value
    }
    func testFrozenRequestSurvivesCloseReopenAndRepeatedPublication() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), input = try input()
        let original = try prepared(store.prepareClipboardRetention(input, bytes: ResourceMemorySource(bytes)))
        XCTAssertNil(original.publication); XCTAssertNil(try store.readResource(input.version.object))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let poison = CaptureExamples.Source(poison: true)
        XCTAssertEqual(try prepared(reopened.prepareClipboardRetention(input, bytes: poison)).request, original.request)
        XCTAssertEqual(poison.reads, 0)
        let saved = try ResourceExamples.output(reopened.publishClipboardRetention(input.reference))
        XCTAssertEqual(saved.content.reference, input.version)
        XCTAssertEqual(try reopened.openResource(.fixed(input.version)).bytes, bytes)
        XCTAssertEqual(try ResourceExamples.output(reopened.publishClipboardRetention(input.reference)), saved)
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(reopened.resolveClipboardRetention(input.reference))), saved)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 1)
        XCTAssertEqual(try reopened.listClipboardRetentions(observation: input.observation.id, limit: 10).items.count, 1)
    }
    func testSameObservationExplicitNewRequestCreatesIndependentObjectSharingBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let observation = UUID(), first = try input(observation: observation), second = try input(observation: observation, index: 1)
        for value in [first, second] {
            _ = try prepared(store.prepareClipboardRetention(value, bytes: ResourceMemorySource(bytes)))
            _ = try ResourceExamples.output(store.publishClipboardRetention(value.reference))
        }
        let page = try store.listClipboardRetentions(observation: observation, limit: 1)
        XCTAssertEqual(page.items.count, 1); XCTAssertNotNil(page.next)
        let next = try store.listClipboardRetentions(observation: observation, limit: 1, after: page.next)
        XCTAssertEqual(next.items.count, 1); XCTAssertNil(next.next)
        XCTAssertNotEqual(page.items[0].input.version.object, next.items[0].input.version.object)
        let a = try XCTUnwrap(store.readResource(first.version.object)), b = try XCTUnwrap(store.readResource(second.version.object))
        XCTAssertEqual(a.content.digest, b.content.digest)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: ResourceExamples.bytesRoot(fixture).path)
            .filter { $0.hasPrefix("blob-") }.count, 1)
    }
    func testChangedSourceOrHeaderDoesNotPublishOrReplaceOriginal() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let invalid = try input(index: 2)
        XCTAssertThrowsError(try store.prepareClipboardRetention(invalid, bytes: ResourceMemorySource(Data("changed".utf8))))
        XCTAssertNil(try store.readClipboardRetention(invalid.reference)); XCTAssertNil(try store.readResource(invalid.version.object))
        let first = try input()
        _ = try prepared(store.prepareClipboardRetention(first, bytes: ResourceMemorySource(bytes)))
        let changed = try input(index: 1, reference: first.reference)
        XCTAssertEqual(try store.prepareClipboardRetention(changed, bytes: CaptureExamples.Source(poison: true)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveImageEdit(first.reference), .rejected(.requestIdentityMismatch))
        XCTAssertNil(try store.readImageEdit(first.reference))
    }
    func testClipboardAndCaptureReserveAnOutputVersionInBothOrdersAndRejectWrongPurposeResolve() throws {
        for clipboardFirst in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let clipboard = try input(index: 3), base = try CaptureExamples.input(index: 3)
            let capture = try CapturedImportInput(reference: base.reference, metadata: clipboard.metadata, version: clipboard.version,
                filename: base.filename, mediaType: base.mediaType, capture: base.capture)
            if clipboardFirst {
                let saved = try prepared(store.prepareClipboardRetention(clipboard, bytes: ResourceMemorySource(bytes)))
                let poison = CaptureExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareCapturedImport(capture, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0); XCTAssertNil(try store.readCapturedImport(capture.reference))
                XCTAssertEqual(try store.resolveCapturedImport(clipboard.reference), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(try ResourceExamples.output(store.publishClipboardRetention(clipboard.reference)).content.reference, clipboard.version)
                XCTAssertEqual(try store.readClipboardRetention(clipboard.reference)?.request, saved.request)
                XCTAssertEqual(try store.resolveCapturedImport(clipboard.reference), .rejected(.requestIdentityMismatch))
            } else {
                let saved = try CaptureExamples.prepared(store.prepareCapturedImport(capture, bytes: CaptureExamples.Source()))
                let poison = CaptureExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareClipboardRetention(clipboard, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0); XCTAssertNil(try store.readClipboardRetention(clipboard.reference))
                XCTAssertEqual(try store.resolveClipboardRetention(capture.reference), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(try ResourceExamples.output(store.publishCapturedImport(capture.reference)).content.reference, capture.version)
                XCTAssertEqual(try store.readCapturedImport(capture.reference)?.request, saved.request)
                XCTAssertEqual(try store.resolveClipboardRetention(capture.reference), .rejected(.requestIdentityMismatch))
            }
            XCTAssertEqual(try store.listResources(limit: 10).items.count, 1)
        }
    }
    func testClipboardAndImageEditReserveAnOutputVersionInBothOrdersAndRejectWrongPurposeResolve() throws {
        for clipboardFirst in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let source = try ImageEditExamples.source(store), clipboard = try input(index: 4), base = try ImageEditExamples.input(source)
            let image = try ImageEditPreparationInput(reference: base.reference, definition: base.definition, encoding: base.encoding,
                target: .createCopy(metadata: clipboard.metadata, version: clipboard.version), filename: base.filename, renderEvidence: base.renderEvidence)
            if clipboardFirst {
                let saved = try prepared(store.prepareClipboardRetention(clipboard, bytes: ResourceMemorySource(bytes)))
                let poison = ImageEditExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareImageEdit(image, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0); XCTAssertNil(try store.readImageEdit(image.reference))
                XCTAssertEqual(try store.resolveImageEdit(clipboard.reference), .rejected(.requestIdentityMismatch))
                _ = try ResourceExamples.output(store.publishClipboardRetention(clipboard.reference))
                XCTAssertEqual(try store.readClipboardRetention(clipboard.reference)?.request, saved.request)
                XCTAssertEqual(try store.resolveImageEdit(clipboard.reference), .rejected(.requestIdentityMismatch))
            } else {
                let saved = try ImageEditExamples.prepared(store.prepareImageEdit(image, bytes: ImageEditExamples.Source()))
                let poison = CaptureExamples.Source(poison: true)
                XCTAssertEqual(try store.prepareClipboardRetention(clipboard, bytes: poison), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(poison.reads, 0); XCTAssertNil(try store.readClipboardRetention(clipboard.reference))
                XCTAssertEqual(try store.resolveClipboardRetention(image.reference), .rejected(.requestIdentityMismatch))
                _ = try ResourceExamples.output(store.publishImageEdit(image.reference))
                XCTAssertEqual(try store.readImageEdit(image.reference)?.request, saved.request)
                XCTAssertEqual(try store.resolveClipboardRetention(image.reference), .rejected(.requestIdentityMismatch))
            }
            XCTAssertEqual(try store.listResources(limit: 10).items.count, 2)
            XCTAssertEqual(try store.readResource(source.metadata.reference.object), source)
        }
    }
    func testClipboardJournalIndexAndMissingPublicationLedgerRejectAdmissionWithoutRepairingTheDatabase() throws {
        for missingPublication in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(), original = try input(index: 5)
            _ = try prepared(store.prepareClipboardRetention(original, bytes: ResourceMemorySource(bytes)))
            if missingPublication {
                _ = try ResourceExamples.output(store.publishClipboardRetention(original.reference))
                try fixture.sql("DELETE FROM requests")
            } else { try fixture.sql("UPDATE resource_outputs SET observation='00000000-0000-4000-8000-999999999999'") }
            XCTAssertThrowsError(try store.readClipboardRetention(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertThrowsError(try store.resolveClipboardRetention(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertThrowsError(try store.publishClipboardRetention(original.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            try store.close()
            let before = try CandidateFileBytes(fixture.url)
            XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        }
    }
    func testPrepareTransactionFailureLeavesNoDurableClaimAndRetainsTheCompleteHeaderOnRetry() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try input(index: 6)
        try fixture.sql("CREATE TRIGGER fail_clipboard_prepare BEFORE INSERT ON resource_outputs BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try store.prepareClipboardRetention(original, bytes: ResourceMemorySource(bytes)))
        XCTAssertNil(try store.readClipboardRetention(original.reference)); XCTAssertNil(try store.resolveClipboardRetention(original.reference))
        XCTAssertNil(try store.readResource(original.version.object))
        try fixture.sql("DROP TRIGGER fail_clipboard_prepare")
        let recovered = try prepared(store.prepareClipboardRetention(original, bytes: ResourceMemorySource(bytes)))
        XCTAssertEqual(recovered.input, original); XCTAssertEqual(recovered.request.reference, original.reference)
        XCTAssertNil(recovered.publication)
        let output = try ResourceExamples.output(store.publishClipboardRetention(original.reference))
        XCTAssertEqual(output.metadata, original.metadata); XCTAssertEqual(output.content.reference, original.version)
        XCTAssertEqual(output.content.digest, original.observation.digest)
        XCTAssertEqual(try store.openResource(.fixed(original.version)).bytes, bytes)
    }
    func testPrepareCommitBusyRemainsUnknownAndTheOriginalCompleteRequestRecoversAfterCloseReopen() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let reader = try DatabaseQueue(path: fixture.url.path)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            do { try reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM resource_outputs"); entered.signal()
                guard release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
            } } catch { XCTFail("Synthetic reader failed to retain its transaction") }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 5) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        let original = try input(index: 7)
        XCTAssertEqual(try store.prepareClipboardRetention(original, bytes: ResourceMemorySource(bytes)), .indeterminate(original.reference))
        XCTAssertNil(try store.readClipboardRetention(original.reference)); XCTAssertNil(try store.resolveClipboardRetention(original.reference))
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 5), .success); finished = true
        let durable = try prepared(store.prepareClipboardRetention(original, bytes: ResourceMemorySource(bytes)))
        XCTAssertEqual(durable.input, original); XCTAssertEqual(durable.request.reference, original.reference)
        try store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, journal: .rollbackDelete)
        defer { try? reopened.close() }
        let poison = CaptureExamples.Source(poison: true)
        let restored = try prepared(reopened.prepareClipboardRetention(original, bytes: poison))
        XCTAssertEqual(poison.reads, 0); XCTAssertEqual(restored.input, original); XCTAssertEqual(restored.request, durable.request)
        let output = try ResourceExamples.output(reopened.publishClipboardRetention(original.reference))
        XCTAssertEqual(output.metadata, original.metadata); XCTAssertEqual(output.content.reference, original.version)
        XCTAssertEqual(try reopened.openResource(.fixed(original.version)).bytes, bytes)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 1)
    }
    func testSchemaEightMainWALAndManagedBytesRemainUntouched() throws {
        let fixture = try TaskStoreExamples()
        var config = Configuration(); config.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: config); defer { try? legacy.close() }
        try legacy.write { db in
            for sql in LegacyClipboardSchema.version8 { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=8")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,8)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
        }
        let root = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let marker = root.appendingPathComponent("original"); try bytes.write(to: marker)
        let wal = URL(fileURLWithPath: fixture.url.path + "-wal")
        let before = try Data(contentsOf: fixture.url), walBefore = try Data(contentsOf: wal)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try Data(contentsOf: fixture.url), before); XCTAssertEqual(try Data(contentsOf: wal), walBefore)
        XCTAssertEqual(try Data(contentsOf: marker), bytes)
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

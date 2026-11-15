import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class CapturedImportFailureTests: XCTestCase {
    func testJournalFailureLeavesNoRecoverableClaimAndPublishFailureKeepsOriginalJournal() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let input = try CaptureExamples.input(), source = CaptureExamples.Source()
        try fixture.sql("CREATE TRIGGER capture_failure BEFORE INSERT ON resource_outputs BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try store.prepareCapturedImport(input, bytes: source))
        XCTAssertNil(try store.readCapturedImport(input.reference)); XCTAssertNil(try store.readResource(input.metadata.reference.object))
        try fixture.sql("DROP TRIGGER capture_failure")
        let saved = try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: source)), reads = source.reads
        try fixture.sql("CREATE TRIGGER capture_failure BEFORE INSERT ON requests BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try store.publishCapturedImport(input.reference))
        XCTAssertEqual(try store.readCapturedImport(input.reference), saved); XCTAssertEqual(source.reads, reads)
        XCTAssertNil(try store.readResource(input.metadata.reference.object))
        try fixture.sql("DROP TRIGGER capture_failure")
        _ = try store.publishCapturedImport(input.reference)
        XCTAssertEqual(source.reads, reads)
    }
    func testPublishedReceiptSurvivesMissingBytesWhileOpenAndPrepareReportUnavailable() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let input = try CaptureExamples.input(), source = CaptureExamples.Source()
        let prepared = try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: source))
        let published = try ResourceExamples.output(store.publishCapturedImport(input.reference))
        try FileManager.default.removeItem(at: ResourceExamples.blob(fixture, published.content))
        let snapshot = try XCTUnwrap(store.readCapturedImport(input.reference)), publication = try XCTUnwrap(snapshot.publication)
        XCTAssertEqual(snapshot.request, prepared.request); XCTAssertEqual(try ResourceExamples.output(publication), published)
        XCTAssertEqual(try store.listCapturedImports(limit: 10).items, [snapshot])
        XCTAssertEqual(try ResourceExamples.output(XCTUnwrap(store.resolveCapturedImport(input.reference))), published)
        XCTAssertEqual(try ResourceExamples.output(store.publishCapturedImport(input.reference)), published)
        XCTAssertThrowsError(try store.openCapturedImport(input.reference)) { XCTAssertEqual($0 as? ResourceValidation, .missingBytes) }
        let poison = CaptureExamples.Source(poison: true)
        XCTAssertThrowsError(try store.prepareCapturedImport(input, bytes: poison)) { XCTAssertEqual($0 as? ResourceValidation, .missingBytes) }
        XCTAssertEqual(poison.reads, 0)
    }
    func testExistingSameKindDifferentPayloadAndOtherKindNeverCreateAKnownConflictingJournal() throws {
        for otherKind in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let input = try CaptureExamples.input(), source = CaptureExamples.Source()
            if otherKind {
                let task = try TaskAggregateExamples.snapshot()
                _ = try store.commit(TaskAggregateExamples.request(.create(task), reference: input.reference))
            } else {
                let version = try store.stageResource(.init(request: input.reference, version: input.version, filename: input.filename,
                    mediaType: input.mediaType, source: source, capture: input.capture))
                let old = input.metadata
                let other = try ResourceMetadata(reference: old.reference, name: "different existing resource",
                    notes: old.notes, createdAt: old.createdAt, modifiedAt: old.modifiedAt)
                _ = try store.commitResource(.init(reference: input.reference, mutation: .create(.init(metadata: other, content: version))))
            }
            XCTAssertEqual(try store.prepareCapturedImport(input, bytes: source), .rejected(.requestIdentityMismatch))
            XCTAssertNil(try store.readCapturedImport(input.reference))
            XCTAssertEqual(try store.listCapturedImports(limit: 10).items.count, 0)
        }
    }
    func testInvalidSourceAndCorruptJournalNeverMasqueradeAsPrepared() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let input = try CaptureExamples.input()
        XCTAssertThrowsError(try store.prepareCapturedImport(input, bytes: CaptureExamples.Source(poison: true)))
        XCTAssertNil(try store.readCapturedImport(input.reference))
        _ = try store.prepareCapturedImport(input, bytes: CaptureExamples.Source())
        try fixture.sql("UPDATE resource_outputs SET input=x'0001'")
        XCTAssertThrowsError(try store.readCapturedImport(input.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }
    func testSchemaSixNonemptyDatabaseAndByteDirectoryArePreservedBeforeAnyNewInitialization() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration); defer { try? legacy.close() }
        let task = try TaskAggregateExamples.snapshot(title: "schema6 original")
        try legacy.write { db in
            for statement in LegacyCaptureSchema.version6 { try db.execute(sql: statement) }
            try db.execute(sql: "PRAGMA user_version=6")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,6)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'task')",
                arguments: [task.definition.reference.object.library.rawValue.uuidString, task.definition.reference.object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO tasks(library,object,revision,payload) VALUES (?,?,?,?)",
                arguments: [task.definition.reference.object.library.rawValue.uuidString, task.definition.reference.object.object.rawValue.uuidString,
                    task.definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(task.definition)])
        }
        let directory = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: directory.appendingPathComponent("keep"))
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["keep"])
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("keep")), Data("original".utf8))
    }
}

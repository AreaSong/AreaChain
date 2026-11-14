import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class OCRFailureTests: XCTestCase {
    func testJobAndRequestInsertFailuresNeverPublishHalfAJob() throws {
        for table in ["ocr_jobs", "requests"] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let (source, resource) = try ResourceExamples.stage(store); _ = try store.commitResource(source)
            let definition = try OCRExamples.definition(source: resource.content.reference)
            let request = OCRStoreExamples.request(.create(definition, revision: .fresh()))
            try fixture.sql("CREATE TRIGGER ocr_failure BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            XCTAssertThrowsError(try store.commitOCR(request))
            XCTAssertNil(try store.readOCRJob(definition.reference)); XCTAssertNil(try store.resolveOCR(request.reference))
            try fixture.sql("DROP TRIGGER ocr_failure")
            XCTAssertEqual(try OCRStoreExamples.output(store.commitOCR(request)).definition, definition)
        }
    }
    func testPageResultAndJobRevisionRollBackTogetherWhenRequestSaveFails() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let job = try OCRStoreExamples.seed(store)
        let result = try OCRExamples.result(job.definition, ordinal: 0)
        let request = OCRStoreExamples.change(job, edit: .recordPage(ordinal: 0, result: result))
        try fixture.sql("CREATE TRIGGER ocr_failure BEFORE INSERT ON requests BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        XCTAssertThrowsError(try store.commitOCR(request))
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), job); XCTAssertNil(try store.resolveOCR(request.reference))
        try fixture.sql("DROP TRIGGER ocr_failure")
        XCTAssertEqual(try OCRStoreExamples.output(store.commitOCR(request)).pages[0].attempts.count, 1)
    }
    func testOCRAndOtherKindsShareGlobalRequestIdentityAndWrongKindResolveIsExplicit() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let initial = try OCRStoreExamples.seed(store)
        let request = OCRStoreExamples.change(initial, edit: .resume); _ = try store.commitOCR(request)
        let task = try TaskAggregateExamples.snapshot(), record = try RecordPersistenceExamples.snapshot()
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(task), reference: request.reference)), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitRecord(RecordPersistenceExamples.operation(.create(record), reference: request.reference)),
                       .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveResource(request.reference), .rejected(.requestIdentityMismatch))
        let other = RecordPersistenceExamples.operation(.create(record)); _ = try store.commitRecord(other)
        XCTAssertEqual(try store.resolveOCR(other.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(initial, edit: .resume, reference: other.reference)), .rejected(.requestIdentityMismatch))
    }
    func testImmutableDefinitionAndLatestRequestPointerDetectCanonicalDatabaseDamage() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let initial = try OCRStoreExamples.seed(store)
        let changed = try OCRJobDefinition(reference: initial.definition.reference, pages: initial.definition.pages,
            configuration: OCRExamples.configuration(languages: ["en-US"]), createdAt: initial.definition.createdAt)
        let forged = try OCRJobSnapshot(definition: changed, revision: initial.revision, pages: initial.pages)
        try store.queue.write { try $0.execute(sql: "UPDATE ocr_jobs SET payload=?", arguments: [OCRSnapshotCoding.encode(forged)]) }
        XCTAssertThrowsError(try store.readOCRJob(initial.definition.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }
    func testSchemaFiveNonemptyDatabaseAndExistingByteDirectoryAreReadOnlyRefused() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration); defer { try? legacy.close() }
        let task = try TaskAggregateExamples.snapshot(title: "schema5 original")
        try legacy.write { db in
            for statement in LegacyOCRSchema.version5 { try db.execute(sql: statement) }
            try db.execute(sql: "PRAGMA user_version=5")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,5)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'task')",
                arguments: [task.definition.reference.object.library.rawValue.uuidString, task.definition.reference.object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO tasks(library,object,revision,payload) VALUES (?,?,?,?)",
                arguments: [task.definition.reference.object.library.rawValue.uuidString, task.definition.reference.object.object.rawValue.uuidString,
                    task.definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(task.definition)])
        }
        let directory = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: directory.appendingPathComponent("keep"))
        let original = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["keep"])
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("keep")), Data("original".utf8))
    }
}

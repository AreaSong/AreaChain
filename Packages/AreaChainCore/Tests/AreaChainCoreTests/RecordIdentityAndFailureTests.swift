import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class RecordIdentityAndFailureTests: XCTestCase {
    func testSameRequestIdentityCannotExecuteInBothTaskAndRecordKindsAndResolveIsNotNil() throws {
        for recordFirst in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let reference = RecordPersistenceExamples.request(DomainExamples.scope.library)
            let record = try RecordPersistenceExamples.snapshot()
            let task = try TaskAggregateExamples.snapshot()
            let recordRequest = RecordPersistenceExamples.operation(.create(record), reference: reference)
            let taskRequest = TaskAggregateExamples.request(.create(task), reference: reference)
            if recordFirst {
                _ = try store.commitRecord(recordRequest)
                XCTAssertEqual(try store.commit(taskRequest), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(try store.resolve(reference), .rejected(.requestIdentityMismatch))
                XCTAssertNil(try store.readTask(task.occurrence.reference))
                XCTAssertNotNil(try store.resolveRecord(reference))
            } else {
                _ = try store.commit(taskRequest)
                XCTAssertEqual(try store.commitRecord(recordRequest), .rejected(.requestIdentityMismatch))
                XCTAssertEqual(try store.resolveRecord(reference), .rejected(.requestIdentityMismatch))
                XCTAssertNil(try store.readRecord(record.metadata.reference.object))
                XCTAssertNotNil(try store.resolve(reference))
            }
        }
    }

    func testCreationFailureAtEveryNewTableLeavesNoRootMetadataBodyOrRequest() throws {
        for table in ["records", "documents", "requests"] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let value = try RecordPersistenceExamples.snapshot()
            let request = RecordPersistenceExamples.operation(.create(value))
            try fixture.sql("CREATE TRIGGER record_failure BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            XCTAssertThrowsError(try store.commitRecord(request))
            XCTAssertNil(try store.readRecord(value.metadata.reference.object))
            XCTAssertNil(try store.resolveRecord(request.reference))
            XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM objects") }, 0)
            try fixture.sql("DROP TRIGGER record_failure")
            XCTAssertEqual(try RecordPersistenceExamples.output(store.commitRecord(request)), value)
        }
    }

    func testEditBodyOrResultFailureRollsBackMetadataRevisionAndModificationTime() throws {
        for target in [("documents", "UPDATE"), ("requests", "INSERT")] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let original = try RecordPersistenceExamples.snapshot()
            _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(original)))
            let edit = try RecordPersistenceExamples.edit(original, title: "new title", edits: [.replaceText(DocumentExamples.block(0), "new body")])
            let request = RecordPersistenceExamples.operation(.edit(edit))
            try fixture.sql("CREATE TRIGGER record_failure BEFORE \(target.1) ON \(target.0) BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            XCTAssertThrowsError(try store.commitRecord(request))
            XCTAssertEqual(try store.readRecord(original.metadata.reference.object), original)
            XCTAssertNil(try store.resolveRecord(request.reference))
        }
    }

    func testRecordPrimitiveWritesAreExplicitlyRejectedAndCannotBypassMetadataCAS() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try RecordPersistenceExamples.snapshot()
        XCTAssertThrowsError(try store.createDocument(original.document)) {
            XCTAssertEqual($0 as? DocumentPersistenceError, .metadataRequired)
        }
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(original)))
        XCTAssertThrowsError(try store.applyDocument([.replaceText(DocumentExamples.block(0), "bypass")],
            context: .init(owner: original.document.owner, expectedRevision: original.document.revision, newRevision: .fresh()))) {
            XCTAssertEqual($0 as? DocumentPersistenceError, .metadataRequired)
        }
        XCTAssertEqual(try store.readRecord(original.metadata.reference.object), original)
    }

    func testBadRequestOrPrivateStoredMetadataRefusesAdmissionAndObjectProjection() throws {
        for damage in ["input=x'0001'", "kind='task'", "commit_id=NULL"] {
            let fixture = try TaskStoreExamples(), store = try fixture.open()
            let value = try RecordPersistenceExamples.snapshot()
            let request = RecordPersistenceExamples.operation(.create(value))
            _ = try store.commitRecord(request)
            try fixture.sql("UPDATE requests SET \(damage)")
            XCTAssertThrowsError(try store.readObjectDocument(value.metadata.reference.object)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
            }
            try store.close()
            let before = try CandidateFileBytes(fixture.url)
            XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        }
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let value = try RecordPersistenceExamples.snapshot()
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(value)))
        let old = value.metadata
        let privateMetadata = RecordMetadata(reference: old.reference, title: old.title, day: old.day,
            createdAt: old.createdAt, modifiedAt: old.modifiedAt, protection: .private)
        try store.queue.write { try $0.execute(sql: "UPDATE records SET payload=?", arguments: [RecordSnapshotCoding.encode(privateMetadata)]) }
        XCTAssertThrowsError(try store.readObjectDocument(old.reference.object)) {
            XCTAssertEqual($0 as? RecordValidation, .unsupportedProtection)
        }
        XCTAssertThrowsError(try store.readBacklinks(to: old.reference.object)) {
            XCTAssertEqual($0 as? RecordValidation, .unsupportedProtection)
        }
    }

    func testSchemaFourReadOnlyRefusesRealSchemaThreeWithBodyAndPreservesOriginalFiles() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? legacy.close() }
        let task = try TaskAggregateExamples.snapshot()
        let oldRecord = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try legacy.write { db in
            for sql in LegacyRecordSchema.version3 { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=3")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,3)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'task')",
                arguments: [task.definition.reference.object.library.rawValue.uuidString, task.definition.reference.object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO tasks(library,object,revision,payload) VALUES (?,?,?,?)",
                arguments: [task.definition.reference.object.library.rawValue.uuidString, task.definition.reference.object.object.rawValue.uuidString,
                    task.definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(task.definition)])
        }
        try legacy.write { db in
            let reference = oldRecord.owner.object
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'record')",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO documents(library,object,kind,object_kind,task,revision,payload) VALUES (?,?,'record','record',NULL,?,?)",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString,
                    oldRecord.revision.rawValue.uuidString, TaskSnapshotCoding.encode(oldRecord)])
        }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(before.wal?.count ?? 0, 0)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        XCTAssertEqual(try legacy.read { try TaskSnapshotCoding.definition(from: XCTUnwrap(Data.fetchOne($0, sql: "SELECT payload FROM tasks"))) },
                       task.definition)
        XCTAssertEqual(try legacy.read { try TaskSnapshotCoding.document(from: XCTUnwrap(Data.fetchOne($0, sql: "SELECT payload FROM documents"))) },
                       oldRecord)
    }
}

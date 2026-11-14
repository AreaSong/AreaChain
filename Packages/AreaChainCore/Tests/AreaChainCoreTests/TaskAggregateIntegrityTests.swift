import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskAggregateIntegrityTests: XCTestCase {
    func testCorruptRequestPayloadBaselineOutputOrIdentityRefusesReadsWritesAndReopen() throws {
        let mutations = ["input=x'0001'", "output=x'0001'", "baseline=x'0001'", "commit_id='invalid'",
                         "invocation='00000000-0000-4000-8000-999999999999'", "commit_id=NULL"]
        for mutation in mutations {
            let fixture = try TaskStoreExamples()
            let store = try fixture.open()
            let initial = try TaskAggregateExamples.snapshot()
            let request = TaskAggregateExamples.request(.create(initial))
            _ = try store.commit(request)
            try fixture.sql("UPDATE requests SET \(mutation)")
            XCTAssertThrowsError(try store.resolve(request.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertThrowsError(try store.readTask(initial.occurrence.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertThrowsError(try store.commit(request)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            try store.close()
            let before = try CandidateFileBytes(fixture.url)
            XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        }
    }

    func testCoherentButIncorrectOutputIsRecomputedFromOriginalBaselineAndRejected() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let initial = try TaskAggregateExamples.snapshot()
        _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
        let request = TaskAggregateExamples.request(TaskAggregateExamples.edit(initial))
        _ = try store.commit(request)
        let incorrect = try TaskAggregateExamples.snapshot(title: "另一份合法标题", body: "另一份合法正文")
        try store.queue.write { db in
            try db.execute(sql: "UPDATE requests SET output = ? WHERE request = ?",
                arguments: [TaskAggregateCoding.encode(incorrect), request.reference.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolve(request.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testWrongLibraryRequestRowAndNamespaceShadowCannotBecomeAcceptedHistory() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let initial = try TaskAggregateExamples.snapshot()
        let request = TaskAggregateExamples.request(.create(initial))
        _ = try store.commit(request)
        try store.queue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys=OFF")
            try db.execute(sql: "UPDATE requests SET library = ?", arguments: [UUID().uuidString])
        }
        XCTAssertThrowsError(try store.resolve(request.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        try store.queue.writeWithoutTransaction { db in
            try db.execute(sql: "UPDATE requests SET library = ?", arguments: [DomainExamples.scope.library.rawValue.uuidString])
            try db.execute(sql: "CREATE TEMP TABLE requests(value TEXT)")
        }
        XCTAssertThrowsError(try store.resolve(request.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertThrowsError(try store.commit(request)) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
    }

    func testNewRequestHistoryParticipatesInLegacyControlledWriteAudit() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let initial = try TaskAggregateExamples.snapshot()
        _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
        let other = DomainExamples.numberedObject(800)
        try store.createTask(DomainExamples.definition(object: other), occurrence: DomainExamples.occurrence(object: other))
        let owner = DocumentOwner(object: other, kind: .taskDescription)
        let document = try DocumentPersistenceExamples.rich(owner)
        try store.fixtureCreateDocument(document)
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        try fixture.sql("UPDATE requests SET output=x'0001'")
        XCTAssertThrowsError(try store.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "不应保存")],
            context: DocumentExamples.context(owner: owner))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertFalse(store.auditSnapshot.hasCommittedRecord)
        XCTAssertEqual(try store.readDocument(owner), document)
    }

    func testSchemaThreeRefusesRealSchemaTwoAndKeepsBytesAndValues() throws {
        let fixture = try TaskStoreExamples()
        let legacy = try DatabaseQueue(path: fixture.url.path)
        let initial = try TaskAggregateExamples.snapshot()
        try legacy.write { db in
            for statement in LegacyRecordSchema.version3.dropLast() {
                try db.execute(sql: statement.replacingOccurrences(of: "format = 3", with: "format = 2"))
            }
            try db.execute(sql: "PRAGMA user_version=2")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,2)",
                arguments: [DomainExamples.scope.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'task')",
                arguments: [initial.definition.reference.object.library.rawValue.uuidString, initial.definition.reference.object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO tasks(library,object,revision,payload) VALUES (?,?,?,?)",
                arguments: [initial.definition.reference.object.library.rawValue.uuidString, initial.definition.reference.object.object.rawValue.uuidString,
                            initial.definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(initial.definition)])
        }
        try legacy.close()
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        var configuration = Configuration(); configuration.readonly = true
        let readOnly = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? readOnly.close() }
        XCTAssertEqual(try readOnly.read { try TaskSnapshotCoding.definition(from: XCTUnwrap(Data.fetchOne($0, sql: "SELECT payload FROM tasks"))) },
                       initial.definition)
    }
}

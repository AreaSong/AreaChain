import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class LocalDataValidationWorkTests: XCTestCase {
    func testMissingSameLibraryParentCannotDisappearFromLeftJoin() throws {
        let fixture = try TaskStoreExamples()
        let store = try seed(fixture, tasks: 1)
        defer { try? store.close() }
        var configuration = Configuration(); configuration.foreignKeysEnabled = false
        let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? external.close() }
        try external.write { db in
            try db.execute(sql: "DELETE FROM occurrences; DELETE FROM tasks")
            let object = DomainExamples.numberedObject(2_000)
            let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: object.object)
            let definition = try DomainExamples.definition(object: foreign)
            try db.execute(sql: "INSERT INTO tasks(library, object, revision, payload) VALUES (?,?,?,?)",
                arguments: [foreign.library.rawValue.uuidString, foreign.object.rawValue.uuidString,
                    definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(definition)])
        }
        XCTAssertThrowsError(try store.queue.read { try TaskStoreSchema.validateDocuments($0) }) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        XCTAssertEqual(try external.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM documents") }, 2)
    }

    func testDuplicateParentMatchCannotExpandDocumentRowsAndBeAccepted() throws {
        let fixture = try TaskStoreExamples()
        let store = try seed(fixture, tasks: 1)
        defer { try? store.close() }
        var configuration = Configuration(); configuration.foreignKeysEnabled = false
        let external = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? external.close() }
        try external.write { try $0.execute(sql: """
            ALTER TABLE tasks RENAME TO original_tasks;
            CREATE VIEW tasks AS SELECT * FROM original_tasks UNION ALL SELECT * FROM original_tasks;
            """) }
        XCTAssertThrowsError(try store.queue.read { try TaskStoreSchema.validateDocuments($0) }) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    private final class Statements: @unchecked Sendable { var sql: [String] = [] }

    private func seed(_ fixture: TaskStoreExamples, tasks: Int = 6) throws -> TemporaryTaskStore {
        let store = try fixture.open()
        for index in 0..<tasks {
            let object = DomainExamples.numberedObject(2_000 + index)
            try store.createTask(DomainExamples.definition(object: object), occurrence: DomainExamples.occurrence(object: object))
            try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(.init(object: object, kind: .taskDescription)))
        }
        try store.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
        return store
    }

    func testValidationPassUsesOneDocumentParentReadInsteadOfOneReadPerTaskBody() throws {
        let fixture = try TaskStoreExamples()
        let store = try seed(fixture)
        defer { try? store.close() }
        let statements = Statements()
        try store.queue.read { db in
            db.trace { event in
                if case .statement(let statement) = event {
                    statements.sql.append(statement.sql.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " "))
                }
            }
            defer { db.trace(options: []) }
            try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope)
        }
        let parentReads = statements.sql.filter { $0.hasPrefix("select revision, payload from tasks where") }
        let joinedReads = statements.sql.filter { $0.contains("from documents d left join tasks t") }
        XCTAssertEqual(parentReads.count, 0)
        XCTAssertEqual(joinedReads.count, 1)
        XCTAssertEqual(try store.readDocument(DocumentExamples.record), try DocumentPersistenceExamples.rich(DocumentExamples.record))
    }

    func testBadTaskPayloadAndTaskRevisionRemainRejectedByDocumentValidation() throws {
        for replacement in ["UPDATE tasks SET payload=x'0001'", "UPDATE tasks SET revision='00000000-0000-4000-8000-000000000999'"] {
            let fixture = try TaskStoreExamples()
            let store = try seed(fixture, tasks: 1)
            defer { try? store.close() }
            try fixture.sql(replacement)
            XCTAssertThrowsError(try store.queue.read { try TaskStoreSchema.validateRelations($0, scope: DomainExamples.scope) }) {
                XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
            }
        }
    }
}

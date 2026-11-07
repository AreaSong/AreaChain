import ApplicationCore
import CoreData
import CoreDataCandidate
import Domain
import GRDB
import LocalData
import TaskStoreCoding
import XCTest

final class DocumentSchemaTests: XCTestCase {
    func testSchemaTwoRejectsRealSQLiteV1WithLiveWALAndPreservesLegacyValues() throws {
        let fixture = try TaskStoreExamples()
        let legacy = try LegacyCandidateExamples.sqliteV1(fixture)
        defer { try? legacy.close() }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(before.wal?.count ?? 0, 0)
        let rowsBefore = try legacy.read { db in try Row.fetchAll(db, sql: "SELECT type, name, sql FROM sqlite_master ORDER BY type, name") }
        for engine in PersistenceEngine.allCases {
            XCTAssertThrowsError(try DocumentPersistenceExamples.open(engine, root: fixture.root)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore)
            }
            XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
            XCTAssertEqual(try legacy.read { try Row.fetchAll($0, sql: "SELECT type, name, sql FROM sqlite_master ORDER BY type, name") }, rowsBefore)
            try legacy.read { db in
                XCTAssertEqual(try Int.fetchOne(db, sql: "PRAGMA user_version"), 1)
                XCTAssertEqual(try TaskSnapshotCoding.definition(from: XCTUnwrap(Data.fetchOne(db, sql: "SELECT payload FROM tasks"))),
                               try DomainExamples.definition())
                XCTAssertEqual(try TaskSnapshotCoding.occurrence(from: XCTUnwrap(Data.fetchOne(db, sql: "SELECT payload FROM occurrences"))),
                               try DomainExamples.occurrence())
            }
        }
    }

    func testSchemaTwoRejectsRealCoreDataV1WithLiveWALAndOldModelCanReopen() throws {
        let fixture = try TaskStoreExamples()
        let legacy = try LegacyCandidateExamples.coreDataV1(fixture)
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(before.wal?.count ?? 0, 0)
        for engine in PersistenceEngine.allCases {
            XCTAssertThrowsError(try DocumentPersistenceExamples.open(engine, root: fixture.root)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore)
            }
            XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
            XCTAssertEqual(try LegacyCandidateExamples.readLegacyCoreData(legacy), try DomainExamples.occurrence())
        }
        try LegacyCandidateExamples.close(legacy)
        let reopened = NSPersistentStoreCoordinator(managedObjectModel: LegacyCandidateExamples.legacyModel())
        _ = try reopened.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: fixture.url,
                                           options: [NSReadOnlyPersistentStoreOption: true])
        defer { try? LegacyCandidateExamples.close(reopened) }
        XCTAssertEqual(try LegacyCandidateExamples.readLegacyCoreData(reopened), try DomainExamples.occurrence())
    }
}

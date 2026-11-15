import ApplicationCore
import CoreContracts
import Foundation
import GRDB
import LocalData
import XCTest

final class ImageEditSchemaTests: XCTestCase {
    func testSchemaSevenMainWALAndExistingByteDirectoryRemainUntouched() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration); defer { try? legacy.close() }
        try legacy.write { db in
            for statement in LegacyImageOutputSchema.version7 { try db.execute(sql: statement) }
            try db.execute(sql: "PRAGMA user_version=7")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,7)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
        }
        let bytesRoot = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: bytesRoot, withIntermediateDirectories: false)
        let marker = bytesRoot.appendingPathComponent("original-unpublished-bytes")
        try Data("own old byte material".utf8).write(to: marker)
        let wal = URL(fileURLWithPath: fixture.url.path + "-wal")
        let mainBefore = try Data(contentsOf: fixture.url), walBefore = try Data(contentsOf: wal), markerBefore = try Data(contentsOf: marker)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try Data(contentsOf: fixture.url), mainBefore); XCTAssertEqual(try Data(contentsOf: wal), walBefore)
        XCTAssertEqual(try Data(contentsOf: marker), markerBefore)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bytesRoot.path), [marker.lastPathComponent])
    }
}

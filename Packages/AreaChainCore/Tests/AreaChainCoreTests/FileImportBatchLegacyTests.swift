import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class FileImportBatchLegacyTests: XCTestCase {
    func testExactSchemaElevenWithMainWALAndManagedBytesIsRejectedWithoutMutation() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        defer { try? legacy.close() }
        try legacy.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_autocheckpoint=0; PRAGMA synchronous=FULL") }
        try legacy.write { db in
            for sql in LegacyFileImportSchema.version11 { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=11")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,11)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
        }
        let byteRoot = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: byteRoot, withIntermediateDirectories: false)
        let first = try resource(fixture, index: 0), second = try resource(fixture, index: 1)
        try legacy.write { try insert(first.snapshot, request: first.request, in: $0) }
        try legacy.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
        let checkpointed = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(checkpointed.main.count, 4096)
        try legacy.write { try insert(second.snapshot, request: second.request, in: $0) }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(try XCTUnwrap(before.wal).count, 0)
        let schemaBefore = try legacy.read { try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE type='table' ORDER BY name") }
        XCTAssertEqual(schemaBefore.count, 14)
        let normalize: (String) -> String = { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        XCTAssertEqual(Set(schemaBefore.map(normalize)), Set(LegacyFileImportSchema.version11.map(normalize)))
        XCTAssertEqual(try legacy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM resources") }, 2)
        XCTAssertNil(try legacy.read { try Row.fetchOne($0, sql: "PRAGMA foreign_key_check") })
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        XCTAssertEqual(try Data(contentsOf: first.url), first.bytes)
        XCTAssertEqual(try Data(contentsOf: second.url), second.bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: byteRoot.path).sorted(),
                       [first.url.lastPathComponent, second.url.lastPathComponent].sorted())
        XCTAssertEqual(try legacy.read { try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE type='table' ORDER BY name") }, schemaBefore)
        XCTAssertEqual(try legacy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }, 11)
    }
    private func resource(_ fixture: TaskStoreExamples, index: Int) throws ->
        (snapshot: ResourceSnapshot, request: LocalResourceRequest, bytes: Data, url: URL) {
        let bytes = Data("own exact schema11 bytes \(index)".utf8), time = try DomainExamples.instant(Double(20 + index))
        let object = DomainExamples.numberedObject(94_000 + index)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()), filename: "original\(index).bin",
            mediaType: "application/octet-stream", byteCount: bytes.count, digest: digest)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Exact old schema11 \(index)",
            createdAt: time, modifiedAt: time)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        let request = LocalResourceRequest(reference: RecordPersistenceExamples.request(object.library), mutation: .create(snapshot))
        let url = ResourceExamples.blob(fixture, content); try bytes.write(to: url)
        return (snapshot, request, bytes, url)
    }
    private func insert(_ snapshot: ResourceSnapshot, request: LocalResourceRequest, in db: Database) throws {
        let object = snapshot.metadata.reference.object, metadata = snapshot.metadata, content = snapshot.content
        try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'resource')",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
        try db.execute(sql: "INSERT INTO resources(library,object,revision,current_revision,created_at,payload) VALUES (?,?,?,?,?,?)",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, metadata.reference.revision.rawValue.uuidString,
                content.reference.contentRevision.rawValue.uuidString, metadata.createdAt.value.timeIntervalSinceReferenceDate,
                try ResourceSnapshotCoding.encode(metadata)])
        try db.execute(sql: "INSERT INTO resource_versions(library,object,revision,digest,byte_count,payload) VALUES (?,?,?,?,?,?)",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, content.reference.contentRevision.rawValue.uuidString,
                content.digest, content.byteCount, try ResourceSnapshotCoding.encode(content)])
        try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'resource',?,NULL,?,?)",
            arguments: [object.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString, request.reference.request.rawValue.uuidString,
                try ResourceSnapshotCoding.encode(request), try ResourceSnapshotCoding.encode(snapshot), UUID().uuidString])
    }
}

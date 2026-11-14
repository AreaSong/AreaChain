import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class ResourceBoundaryTests: XCTestCase {
    func testOldSchemaFourRefusesBeforeAnyByteDirectoryAndPreservesDatabaseAndWAL() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration); defer { try? legacy.close() }
        let task = try TaskAggregateExamples.snapshot(title: "old schema original")
        try legacy.write { db in
            for statement in LegacyResourceSchema.version4 { try db.execute(sql: statement) }
            try db.execute(sql: "PRAGMA user_version=4")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,4)", arguments: [DomainExamples.scope.library.rawValue.uuidString])
            let reference = task.definition.reference
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'task')",
                arguments: [reference.object.library.rawValue.uuidString, reference.object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO tasks(library,object,revision,payload) VALUES (?,?,?,?)",
                arguments: [reference.object.library.rawValue.uuidString, reference.object.object.rawValue.uuidString,
                    reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(task.definition)])
        }
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ResourceExamples.bytesRoot(fixture).path))
        let owned = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false)
        try Data("pre-existing original".utf8).write(to: owned.appendingPathComponent("keep"))
        XCTAssertThrowsError(try fixture.open())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: owned.path), ["keep"])
        XCTAssertEqual(try Data(contentsOf: owned.appendingPathComponent("keep")), Data("pre-existing original".utf8))
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
    }

    func testByteWriteFailureRootSymlinkAndWrongScopeCannotPublish() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let root = ResourceExamples.bytesRoot(fixture)
        try Data("occupied".utf8).write(to: root)
        XCTAssertThrowsError(try ResourceExamples.stage(store))
        XCTAssertEqual(try store.listResources(limit: 10).items.count, 0)
        try FileManager.default.removeItem(at: root)
        let outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: outside)
        XCTAssertThrowsError(try ResourceExamples.stage(store)) { XCTAssertEqual($0 as? ResourceValidation, .invalidLocation) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        let foreign = ObjectRef(library: .fresh(), object: .fresh())
        XCTAssertThrowsError(try store.stageResource(.init(request: RecordPersistenceExamples.request(foreign.library),
            version: .init(object: foreign, contentRevision: .fresh()), filename: "foreign", mediaType: "text/plain", data: Data()))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
    }

    func testBlobSymlinkVerificationFailureAndStageIdentityCannotOverwriteSharedBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, value) = try ResourceExamples.stage(store)
        let blob = ResourceExamples.blob(fixture, value.content), outside = fixture.root.appendingPathComponent("unowned")
        try FileManager.default.copyItem(at: blob, to: outside)
        try FileManager.default.removeItem(at: blob)
        try FileManager.default.createSymbolicLink(at: blob, withDestinationURL: outside)
        XCTAssertThrowsError(try store.commitResource(request)) { XCTAssertEqual($0 as? ResourceValidation, .invalidLocation) }
        XCTAssertNil(try store.resolveResource(request.reference))
        try FileManager.default.removeItem(at: blob)
        try Data("wrong".utf8).write(to: blob)
        XCTAssertThrowsError(try store.commitResource(request)) { XCTAssertEqual($0 as? ResourceValidation, .corruptBytes) }
        XCTAssertThrowsError(try ResourceExamples.stage(store, index: 1, request: request.reference))
        XCTAssertEqual(try Data(contentsOf: outside), Data("synthetic file".utf8))
    }

    func testCurrentReferencesAndRemovingOneRelationPreserveResourceAndByteIdentity() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, resource) = try ResourceExamples.stage(store); _ = try store.commitResource(request)
        let target = resource.metadata.reference.object
        let object = DomainExamples.numberedObject(20_000)
        let record = try ContentSearchExamples.record(store, blocks: [
            DocumentExamples.reference(0, occurrence: 0, target: .current(target), owner: object),
            DocumentExamples.reference(1, occurrence: 1, target: .fixed(resource.content.reference), owner: object)])
        XCTAssertEqual(try store.readBacklinks(to: target).count, 2)
        let edit = try RecordPersistenceExamples.edit(record, title: record.metadata.title, edits: [.remove(DocumentExamples.block(0))])
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.edit(edit)))
        XCTAssertEqual(try store.readBacklinks(to: target).count, 1)
        XCTAssertEqual(try store.openResource(.current(target)).bytes, Data("synthetic file".utf8))
        XCTAssertEqual(try store.listResources(limit: 20).items.count, 1)
    }

    func testPrivateIntentAndStoredPrivateMetadataAreUnsupported() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store)
        let old = original.metadata
        let metadata = try ResourceMetadata(reference: old.reference, name: old.name, notes: old.notes,
            createdAt: old.createdAt, modifiedAt: old.modifiedAt, protection: .private)
        let proposal = try ResourceSnapshot(metadata: metadata, content: original.content)
        XCTAssertThrowsError(try store.commitResource(.init(reference: request.reference, mutation: .create(proposal)))) {
            XCTAssertEqual($0 as? ResourceValidation, .unsupportedProtection)
        }
        _ = try store.commitResource(request)
        try store.queue.write { try $0.execute(sql: "UPDATE resources SET payload=?", arguments: [ResourceSnapshotCoding.encode(metadata)]) }
        XCTAssertThrowsError(try store.readResource(old.reference.object)) { XCTAssertEqual($0 as? ResourceValidation, .unsupportedProtection) }
    }
}

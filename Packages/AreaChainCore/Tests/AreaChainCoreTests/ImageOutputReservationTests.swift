import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import TaskStoreCoding
import GRDB
import XCTest

final class ImageOutputReservationTests: XCTestCase {
    func testCaptureOutputCannotBeRegisteredByAnotherOrdinaryResourceCreate() throws { try checkReservation("capture") }
    func testImageCopyOutputCannotBeRegisteredByAnotherOrdinaryResourceCreate() throws { try checkReservation("copy") }
    func testImageUpdateOutputCannotBeRegisteredByAnotherOrdinaryResourceEdit() throws { try checkReservation("update") }

    private func checkReservation(_ scenario: String) throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let request: LocalResourceRequest, publish: () throws -> CommitOutcome<ResourceSnapshot>
        if scenario == "capture" {
            let input = try CaptureExamples.input()
            request = try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: CaptureExamples.Source())).request
            publish = { try store.publishCapturedImport(input.reference) }
        } else {
            let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source, copy: scenario == "copy")
            request = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source())).request
            publish = { try store.publishImageEdit(input.reference) }
        }
        let content: ResourceContentVersion, metadata: ResourceMetadata
        switch request.mutation {
        case .create(let value): content = value.content; metadata = value.metadata
        case .edit(let value): content = value.content; metadata = value.metadata
        case .setRecycled: return XCTFail("资源生命周期不是输出准备")
        }
        let rival = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let changed = try store.stageResource(.init(request: rival, version: content.reference,
            filename: content.filename, mediaType: content.mediaType, data: Data("rival bytes must remain unpublished".utf8)))
        let proposed = try ResourceMetadata(reference: .init(object: metadata.reference.object, revision: .fresh()),
            name: "Rival", notes: metadata.notes, createdAt: metadata.createdAt, modifiedAt: DomainExamples.instant(30))
        let mutation: LocalResourceMutation
        if let current = try store.readResource(metadata.reference.object) {
            mutation = .edit(.init(metadata: proposed, expectedRevision: current.metadata.reference.revision, content: changed))
        } else { mutation = try .create(.init(metadata: proposed, content: changed)) }
        XCTAssertEqual(try store.commitResource(.init(reference: rival, mutation: mutation)), .rejected(.requestIdentityMismatch))
        let saved = try ResourceExamples.output(publish())
        XCTAssertEqual(saved.content, content); XCTAssertEqual(saved.metadata, metadata)
        XCTAssertNil(try store.resolveResource(rival))
    }
    func testMetadataOnlyEditOfAPublishedVersionDoesNotClaimItsLineageAgain() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        _ = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        let saved = try ResourceExamples.output(store.publishImageEdit(input.reference))
        let old = saved.metadata
        let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()), name: "Later title",
            notes: old.notes, createdAt: old.createdAt, modifiedAt: DomainExamples.instant(30))
        let changed = try ResourceExamples.output(store.commitResource(.init(reference: RecordPersistenceExamples.request(DomainExamples.scope.library),
            mutation: .edit(.init(metadata: metadata, expectedRevision: old.reference.revision, content: saved.content)))))
        XCTAssertEqual(changed.metadata, metadata); XCTAssertEqual(changed.content, saved.content)
        XCTAssertEqual(try store.readImageEditOutput(saved.content.reference)?.input, input)
    }
    func testExistingOutputVersionMustHaveTheExactJournalDescriptorOnAdmission() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source, copy: false)
        _ = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        let wrong = try store.stageResource(.init(request: RecordPersistenceExamples.request(DomainExamples.scope.library),
            version: input.target.version, filename: input.filename, mediaType: input.encoding.mediaType, data: Data("wrong descriptor".utf8)))
        let connection = try DatabaseQueue(path: fixture.url.path); defer { try? connection.close() }
        try connection.write { db in
            try db.execute(sql: "INSERT INTO resource_versions(library,object,revision,digest,byte_count,payload) VALUES (?,?,?,?,?,?)",
                arguments: [wrong.reference.object.library.rawValue.uuidString, wrong.reference.object.object.rawValue.uuidString,
                    wrong.reference.contentRevision.rawValue.uuidString, wrong.digest, wrong.byteCount, try ResourceSnapshotCoding.encode(wrong)])
        }
        XCTAssertThrowsError(try store.readImageEditOutput(wrong.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.readResource(source.metadata.reference.object)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    func testPublishedOutputCannotLoseItsOriginalReceiptAndBecomePreparedAgain() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source)
        _ = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: ImageEditExamples.Source()))
        let published = try ResourceExamples.output(store.publishImageEdit(input.reference))
        XCTAssertEqual(try store.readImageEditOutput(input.target.version)?.request.reference, input.reference)
        let connection = try DatabaseQueue(path: fixture.url.path); defer { try? connection.close() }
        try connection.write { db in
            try db.execute(sql: "DELETE FROM requests WHERE library=? AND invocation=? AND request=?",
                arguments: [input.reference.library.rawValue.uuidString, input.reference.invocation.rawValue.uuidString,
                    input.reference.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.readImageEditOutput(published.content.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.resolveImageEdit(input.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.publishImageEdit(input.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

}

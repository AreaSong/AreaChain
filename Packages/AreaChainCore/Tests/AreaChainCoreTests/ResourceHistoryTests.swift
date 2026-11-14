import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class ResourceHistoryTests: XCTestCase {
    func testCommittedOldVersionCannotDisappearOrBeRewrittenWhileRequestStillClaimsIt() throws {
        for missing in [true, false] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let (request, original) = try ResourceExamples.stage(store); _ = try store.commitResource(request)
            let next = RecordPersistenceExamples.request(DomainExamples.scope.library), old = original.metadata
            let version = try store.stageResource(.init(request: next,
                version: .init(object: old.reference.object, contentRevision: .fresh()), filename: "next", mediaType: "text/plain", data: Data("next".utf8)))
            let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()),
                name: old.name, notes: old.notes, createdAt: old.createdAt, modifiedAt: DomainExamples.instant(20))
            _ = try store.commitResource(.init(reference: next, mutation: .edit(.init(metadata: metadata,
                expectedRevision: old.reference.revision, content: version))))
            if missing {
                try store.queue.write { try $0.execute(sql: "DELETE FROM resource_versions WHERE revision=?",
                    arguments: [original.content.reference.contentRevision.rawValue.uuidString]) }
            } else {
                let forged = try ResourceContentVersion(reference: original.content.reference, filename: "rewritten name",
                    mediaType: original.content.mediaType, byteCount: original.content.byteCount, digest: original.content.digest)
                try store.queue.write { try $0.execute(sql: "UPDATE resource_versions SET payload=? WHERE revision=?",
                    arguments: [ResourceSnapshotCoding.encode(forged), original.content.reference.contentRevision.rawValue.uuidString]) }
            }
            XCTAssertThrowsError(try store.readResource(old.reference.object)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertThrowsError(try store.resolveResource(request.reference)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        }
    }
}

import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

final class ResourceRequestEvidenceAuditTests: XCTestCase {
    func testFullAuditUsesValidatedResourceLifecycleRequestsAndOriginalTimes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (create, initial) = try ResourceExamples.stage(store)
        _ = try ResourceExamples.output(store.commitResource(create))
        let recycle = try status(initial, recycled: true, time: 201)
        let archived = try ResourceExamples.output(store.commitResource(recycle))
        let restore = try status(archived, recycled: false, time: 302)
        let restored = try ResourceExamples.output(store.commitResource(restore))
        let noChange = try status(restored, recycled: false, time: 403)
        guard case .noChange = try store.commitResource(noChange) else { return XCTFail("Expected no change") }

        try store.queue.read { db in
            var reads = 0
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT * FROM requests WHERE library = ?") { reads += 1 }
            }
            defer { db.trace(nil) }
            let full = try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope)
            XCTAssertEqual(reads, 0)
            XCTAssertEqual(full.snapshot, try BusinessEffectLedger.project(db, scope: DomainExamples.scope).snapshot)
            XCTAssertEqual(reads, 3)
            XCTAssertEqual(full.snapshot.events.map(\.kind), [.resourceRestore, .resourceRecycle, .resource])
            XCTAssertEqual(full.snapshot.events.compactMap(\.request), [restore.reference, recycle.reference, create.reference])
            for (request, time) in [(recycle, 201.0), (restore, 302.0)] {
                let fact = try XCTUnwrap(BusinessEffectLedger.read(request.reference, in: db, scope: DomainExamples.scope))
                XCTAssertEqual(fact.lifecycleTime, try DomainExamples.instant(time))
            }
        }
        XCTAssertEqual(try store.readResource(restored.metadata.reference.object), restored)
    }

    func testExternalLifecycleTimeCorruptionStillBlocksReadsAndPublication() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (create, initial) = try ResourceExamples.stage(store)
        _ = try ResourceExamples.output(store.commitResource(create))
        let recycle = try status(initial, recycled: true, time: 201)
        _ = try ResourceExamples.output(store.commitResource(recycle))
        let (pending, pendingValue) = try ResourceExamples.stage(store, index: 1)
        let external = try DatabaseQueue(path: fixture.url.path)
        defer { try? external.close() }
        let occurrence = try external.read { try XCTUnwrap(Double.fetchOne($0,
            sql: "SELECT occurred FROM business_effects WHERE kind='resourceRecycle'")) }
        let editTime = "UPDATE business_effects SET occurred=? WHERE kind='resourceRecycle'"
        try external.write { try $0.execute(sql: editTime, arguments: [occurrence + 1]) }
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.commitResource(pending)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        try external.write { try $0.execute(sql: editTime, arguments: [occurrence]) }
        XCTAssertNil(try store.resolveResource(pending.reference))
        XCTAssertNil(try store.readResource(pendingValue.metadata.reference.object))
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(pending)), pendingValue)
    }

    func testPostWriteProjectionFailureRollsBackRegistrationAndAllowsRetry() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (create, original) = try ResourceExamples.stage(store)
        _ = try ResourceExamples.output(store.commitResource(create))
        let history = try store.readBusinessHistory()
        let (later, value) = try ResourceExamples.stage(store, index: 1)
        try fixture.sql("""
            CREATE TRIGGER damage_resource_effect AFTER INSERT ON requests
            WHEN NEW.kind='resource' BEGIN UPDATE business_effects SET occurred=999 WHERE ordinal=1; END
            """)
        XCTAssertThrowsError(try store.commitResource(later)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertEqual(try store.readBusinessHistory(), history)
        XCTAssertEqual(try store.readResource(original.metadata.reference.object), original)
        XCTAssertNil(try store.resolveResource(later.reference))
        XCTAssertNil(try store.readResource(value.metadata.reference.object))
        try fixture.sql("DROP TRIGGER damage_resource_effect")
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(later)), value)
    }

    func testCancelledResourceProjectionCannotBeReusedOnRetry() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let (request, resource) = try ResourceExamples.stage(store)
        _ = try ResourceExamples.output(store.commitResource(request))
        let token = ContentSearchCancellation()
        try store.queue.read { db in
            db.trace { event in
                if case .statement(let statement) = event, statement.sql == "SELECT * FROM business_effects ORDER BY ordinal" { token.cancel() }
            }
            defer { db.trace(nil) }
            XCTAssertThrowsError(try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope, cancellation: token)) {
                XCTAssertEqual($0 as? ContentSearchError, .cancelled)
            }
            XCTAssertTrue(token.isCancelled)
            XCTAssertEqual(try TaskStoreSchema.validateRelations(db, scope: DomainExamples.scope, cancellation: .init()).snapshot.total, 1)
        }
        XCTAssertEqual(try store.readResource(resource.metadata.reference.object), resource)
    }

    private func status(_ value: ResourceSnapshot, recycled: Bool, time: Double) throws -> LocalResourceRequest {
        let at = try DomainExamples.instant(time)
        let ref = RecordPersistenceExamples.request(value.metadata.reference.object.library)
        return .init(reference: ref, mutation: .setRecycled(.init(expected: value.metadata.reference, newRevision: .fresh(),
            modifiedAt: at, recycled: recycled, effectiveAt: at)))
    }
}

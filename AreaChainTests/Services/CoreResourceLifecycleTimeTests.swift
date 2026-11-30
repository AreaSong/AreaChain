import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreResourceLifecycleTimeTests {
    @Test func lifecyclePreparationAndLostReplyKeepTheOriginalTimeAndLaterInput() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let initial = try await f.seed(), object = initial.metadata.reference.object
        let future = try Instant(f.clock.date.addingTimeInterval(5_000))
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: initial.metadata.name,
            notes: "Independent later metadata", createdAt: initial.metadata.createdAt, modifiedAt: future)
        let ref = CommitRequestRef(library: f.library, invocation: .fresh(), request: .fresh())
        let update = LocalResourceRequest(reference: ref, mutation: .edit(.init(
            metadata: metadata, expectedRevision: initial.metadata.reference.revision, content: initial.content)))
        guard case .committed = try f.store.commitResource(update) else { Issue.record("Expected later metadata"); return }
        let seen = try f.session.readTarget(.reference(object))
        let frozenTime = try Instant(f.clock.date)
        let prepared = try f.session.beginLifecycle(seen, recycled: true, command: nil)
        f.clock.date = f.clock.date.addingTimeInterval(1_000)
        f.session.creator.name = "Later independent input"
        f.port.next = .lostReply
        #expect(!(await f.session.finishSave(prepared)))
        #expect(f.session.pendingRequest(object) == prepared.request)
        #expect(await f.session.resolve(object))
        let archived = try f.store.readRecycledResourceTarget(.reference(object))
        let row = try f.store.readTrashTarget(.object(object, kind: .resource))
        #expect(row.recycledAt == frozenTime && archived.metadata.modifiedAt == future)
        #expect(f.session.creator.name == "Later independent input")
        let original = try #require(f.port.requests.last)
        guard case .setRecycled(let edit) = original.mutation else { Issue.record("Expected lifecycle request"); return }
        #expect(edit.effectiveAt == frozenTime && original.reference == prepared.request)
        guard case .alreadyCommitted = try f.store.commitResource(original) else { Issue.record("Expected old receipt"); return }
        #expect(try f.store.readTrashTarget(.object(object, kind: .resource)) == row)
    }
}

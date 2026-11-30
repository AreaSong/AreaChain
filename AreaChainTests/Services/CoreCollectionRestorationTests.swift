import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCollectionRestorationTests {
    @Test func futureMetadataDoesNotTurnIntoRecycleTimeAndClockBackRollsBack() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        let object = ObjectRef(library: f.workspace.library, object: .fresh())
        let now = Date.now, future = try Instant(now + 100_000)
        let original = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()), title: "Stamped",
            createdAt: Instant(now - 600), modifiedAt: future, members: [])
        guard case .committed = try f.store.commitCollection(f.request(.create(original))) else {
            Issue.record("Expected collection fixture"); return
        }
        try await f.submit("/collection delete Stamped")
        let sent = try #require(f.port.requests.last)
        guard case .delete(let edit) = sent.mutation else { Issue.record("Expected original request"); return }
        let writtenTime = try #require(edit.effectiveAt)
        let tombstone = try f.read(object)
        #expect(writtenTime < future && tombstone.modifiedAt == future)
        #expect(try f.store.readTrashTarget(.object(object, kind: .collection)).recycledAt == writtenTime)
        let reversed = try Instant(writtenTime.value - 1)
        let attempt = f.request(.restore(.init(object: object, expectedRevision: tombstone.reference.revision,
            newRevision: .fresh(), modifiedAt: future, effectiveAt: reversed)))
        #expect(try f.store.commitCollection(attempt) == .rejected(.expectedStateMismatch))
        #expect(try f.store.resolveCollection(attempt.reference) == nil && f.read(object) == tombstone)
    }

    @Test func restoresPinnedTombstoneAndReconcilesOldReceiptsAcrossColdReopen() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        try await f.submit("/collection create --title Original")
        let original = try #require(f.collections.items.first)
        let identity = f.word(original.reference.object)
        let create = try #require(f.port.requests.last)
        try await f.submit("/collection delete Original")
        let deletion = try #require(f.port.requests.last)
        let tombstone = try f.read(original.reference.object)
        let obsolete = "/collection restore \(identity) --revision \(original.reference.revision.rawValue)"
        await f.reject(obsolete)
        #expect(f.port.requests.count == 2 && f.collections.messageKey == "collections.rejected")
        try await f.submit("/collection list --scope recycled")
        #expect(f.collections.listMode == .recycled && f.collections.displayedItems == [tombstone])
        f.port.mode = .lostReply
        let source = "/collection restore Original --revision \(tombstone.reference.revision.rawValue)"
        await f.reject(source)
        let restoration = try #require(f.port.requests.last)
        #expect(f.collections.pendingReferences == [restoration.reference])
        try #require(f.collections.messageKey == "collections.uncertain")
        #expect(throws: CoreCollectionFailure.unresolved) {
            try f.collections.restore(.reference(original.reference.object), revision: nil)
        }
        f.port.mode = .normal
        f.workspace.tasks.commandDraft = "Later input"
        try f.collections.recover(restoration.reference, retry: true)
        await f.collections.work?.value
        let restored = try f.read(original.reference.object)
        #expect(restored.members == original.members && !restored.isDeleted && restored.reference.object == original.reference.object)
        #expect(f.port.requests.count == 3 && f.workspace.tasks.commandDraft == "Later input" && f.collections.pending.isEmpty)
        try await f.submit("/collection restore \(identity) --revision \(restored.reference.revision.rawValue)")
        #expect(f.collections.messageKey == "collections.alreadyActive")
        try await f.submit("/collection rename Original --title Later")
        let renamed = try f.read(original.reference.object)
        for request in [create, deletion, restoration] {
            try f.collections.recover(request.reference, retry: false)
            await f.collections.work?.value
            #expect(f.collections.items == [renamed])
            #expect(f.collections.messageKey == "collections.verified")
        }
        try await f.submit("/collection delete Later")
        let latest = try f.read(original.reference.object)
        try f.store.close()
        let reopened = try f.disk.slot.openExisting().store; defer { try? reopened.close() }
        let fresh = CoreCollectionsSession(port: reopened, library: f.workspace.library, commandBuffer: .init())
        try await verifyHistory([create, deletion, restoration], current: latest, in: fresh)
    }

    private func verifyHistory(_ requests: [LocalCollectionRequest], current: ManualCollectionSnapshot,
                               in fresh: CoreCollectionsSession) async throws {
        for request in requests {
            try fresh.recover(request.reference, retry: false)
            await fresh.work?.value
            #expect(fresh.items.isEmpty && fresh.recycledItems == [current] && fresh.messageKey == "collections.verifiedDeleted")
        }
    }

    @Test func recycledPaginationAndNonactiveDirtyDraftSurviveModeChanges() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        try await f.submit("/collection create --title Keep")
        let keep = try #require(f.collections.activeDraft)
        keep.title = "Unsaved original title"
        try await f.submit("/collection create --title Other")
        try await f.submit("/collection open Other")
        let keepObject = keep.baseline.reference.object
        let time = try Instant(.now)
        try f.recycleDirectly(keep.baseline, at: time)
        for index in 0..<51 {
            let object = ObjectRef(library: f.workspace.library, object: .fresh())
            let collection = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()),
                title: "Recycled \(index)", createdAt: time, modifiedAt: time, members: [])
            _ = try f.store.commitCollection(f.request(.create(collection)))
            try f.recycleDirectly(collection, at: time)
        }
        try await f.submit("/集合 列表 --scope recycled")
        let first = f.collections.displayedItems
        #expect(first.count == 50 && f.collections.displayedNext != nil)
        try await f.submit("/collection more")
        #expect(f.collections.displayedItems.count == 52 && f.collections.displayedNext == nil)
        #expect(Array(f.collections.displayedItems.prefix(50)) == first)
        #expect(f.collections.recycledDrafts.first === keep && !f.collections.canClose)
        let restore = "/collection restore " + f.word(keepObject)
        let writes = f.port.requests.count
        await f.reject(restore)
        #expect(f.port.requests.count == writes && keep.title == "Unsaved original title")
        try await f.submit("/collection list")
        #expect(f.collections.listMode == .active && f.collections.displayedItems.map(\.title) == ["Other"])
        #expect(f.collections.recycledDrafts.first === keep)
        #expect(f.workspace.invokeCollection(.discard, input: .init(target: .reference(keepObject))))
        #expect(f.collections.canClose)
        try await f.submit(restore)
        #expect(f.collections.items.contains { $0.reference.object == keepObject && $0.title == "Keep" })
    }

    @Test func lateDeleteAcknowledgementRequiresProofEvenAfterSeeingAnExternalActiveValue() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        try await f.submit("/collection create --title Original")
        let original = try #require(f.collections.items.first), object = original.reference.object
        f.port.mode = .lostReply
        await f.reject("/collection delete Original")
        let deletion = try #require(f.port.requests.last)
        let tombstone = try f.read(object)
        let mutation = LocalCollectionMutation.restore(.init(object: object, expectedRevision: tombstone.reference.revision,
            newRevision: .fresh(), modifiedAt: tombstone.modifiedAt, effectiveAt: tombstone.modifiedAt))
        _ = try f.store.commitCollection(f.request(mutation))
        let restored = try f.read(object)
        try await f.submit("/collection list")
        #expect(f.collections.items == [restored])
        f.port.mode = .normal
        f.port.readOverride = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()),
            title: "Invalid active projection", createdAt: restored.createdAt, modifiedAt: restored.modifiedAt, members: restored.members)
        try f.collections.recover(deletion.reference, retry: true)
        await f.collections.work?.value
        #expect(f.collections.messageKey == "collections.savedRefreshFailed" && f.collections.pending.isEmpty)
        #expect(f.port.restorationChecks.last?.map(\.tombstone) == [tombstone])
        #expect(f.collections.items == [restored] && f.port.requests.count == 2)
        let invalid = try #require(f.port.readOverride)
        f.port.page = .init(items: [invalid], next: nil)
        await f.reject("/collection list")
        #expect(f.collections.items == [restored])
        f.port.page = nil
        f.port.readOverride = nil
        try f.collections.recover(deletion.reference, retry: true)
        await f.collections.work?.value
        #expect(f.collections.items == [restored] && f.collections.messageKey == "collections.verified")
        #expect(f.port.requests.count == 2)
    }

    @Test func lateCreateAcknowledgementRetiresTheOldOutputWhenCurrentWasAlreadyObserved() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        f.port.mode = .lostReply
        await f.reject("/collection create --title Original")
        let creation = try #require(f.port.requests.last), object = creation.mutation.target
        let original = try f.read(object)
        let renamed = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()),
            title: "Current title", createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: [])
        _ = try f.store.commitCollection(f.request(.replace(renamed, expectedRevision: original.reference.revision)))
        try await f.submit("/collection list")
        #expect(f.collections.items == [renamed])
        f.port.mode = .normal
        try f.collections.recover(creation.reference, retry: true)
        await f.collections.work?.value
        #expect(f.collections.items == [renamed] && f.collections.pending.isEmpty)
        f.port.page = .init(items: [original], next: nil)
        await f.reject("/collection list")
        #expect(f.collections.items == [renamed])
    }

    @Test func earlierDeleteAcknowledgementDoesNotReplaceTheNewerHistoricalTombstoneAnchor() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        try await f.submit("/collection create --title Original")
        let before = try #require(f.collections.items.first)
        let object = before.reference.object
        f.port.mode = .lostReply
        await f.reject("/collection delete Original")
        let olderDeletion = try #require(f.port.requests.last)
        let olderTombstone = try f.read(object)
        _ = try f.store.commitCollection(f.request(.restore(.init(object: object, expectedRevision: olderTombstone.reference.revision,
            newRevision: .fresh(), modifiedAt: olderTombstone.modifiedAt, effectiveAt: olderTombstone.modifiedAt))))
        let active = try f.read(object)
        let recent = f.request(.delete(.init(object: object, expectedRevision: active.reference.revision,
            newRevision: .fresh(), modifiedAt: active.modifiedAt, effectiveAt: active.modifiedAt)))
        _ = try f.store.commitCollection(recent)
        let latest = try f.read(object)
        f.port.readOverride = active
        f.port.mode = .normal
        try f.collections.recover(recent.reference, retry: false)
        await f.collections.work?.value
        #expect(f.port.restorationChecks.last?.map(\.tombstone) == [latest])
        try f.collections.recover(olderDeletion.reference, retry: true)
        await f.collections.work?.value
        #expect(f.port.restorationChecks.last?.map(\.tombstone) == [latest, olderTombstone])
        #expect(f.collections.messageKey == "collections.savedRefreshFailed")
        #expect(f.collections.items == [before])
    }

    @Test func collectionPagePublishesOnlyAfterEveryCurrentHeadIsVerified() async throws {
        let f = try OrdinaryCollectionRestorationFixture(); defer { f.close() }
        for name in ["First", "Second"] {
            try await f.submit("/collection create --title \(name)")
            try await f.submit("/collection delete \(name)")
        }
        try await f.submit("/collection list --scope recycled")
        let recycled = f.collections.recycledItems, cursor = f.collections.displayedNext
        #expect(recycled.count == 2)
        for tombstone in recycled {
            let restoration = CollectionRestoration(object: tombstone.reference.object, expectedRevision: tombstone.reference.revision,
                newRevision: .fresh(), modifiedAt: tombstone.modifiedAt, effectiveAt: tombstone.modifiedAt)
            _ = try f.store.commitCollection(f.request(.restore(restoration)))
        }
        let current = try f.store.listCollections(limit: 50).items
        var displayed: [ManualCollectionSnapshot] = []
        f.collections.onDisplaySnapshot = { displayed.append($0) }
        for reply in [RestorationReplyMode.reversed, .missing, .repeated, .denied] {
            f.port.restorationReply = reply
            let calls = f.port.restorationChecks.count
            await f.reject("/collection list")
            #expect(f.port.restorationChecks.count == calls + 1)
            #expect(f.port.restorationChecks.last?.map(\.tombstone) == recycled)
            #expect(f.collections.items.isEmpty && f.collections.recycledItems == recycled && displayed.isEmpty)
            #expect(f.collections.listMode == .recycled && f.collections.displayedNext == cursor)
        }
        f.port.restorationReply = .normal
        try await f.submit("/collection list")
        #expect(f.collections.listMode == .active && f.collections.items == current && displayed == current)
        #expect(f.collections.recycledItems.isEmpty)
    }
}

@MainActor private final class OrdinaryCollectionRestorationFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let workspace: CoreWorkspaceSession
    let collections: CoreCollectionsSession
    let port: CollectionAppFaultPort

    init() throws {
        disk = try OrdinaryLibraryWorkspaceFixture()
        let opened = try disk.slot.createAndOpen()
        store = opened.store
        workspace = try CoreWorkspaceAssembly(port: store, library: opened.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        port = CollectionAppFaultPort(store)
        collections = .init(port: port, library: opened.library, commandBuffer: workspace.tasks.commandBuffer)
        workspace.installCollections(collections)
    }

    func close() { try? store.close() }
    func read(_ object: ObjectRef) throws -> ManualCollectionSnapshot {
        let saved = try store.readCollection(object)
        return try #require(saved)
    }
    func word(_ object: ObjectRef) -> String { "id:\(object.library.rawValue)/\(object.object.rawValue)" }
    func request(_ mutation: LocalCollectionMutation) -> LocalCollectionRequest {
        .init(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()), mutation: mutation)
    }
    func recycleDirectly(_ value: ManualCollectionSnapshot, at time: Instant) throws {
        let result = try store.commitCollection(request(.delete(.init(object: value.reference.object,
            expectedRevision: value.reference.revision, newRevision: .fresh(), modifiedAt: time, effectiveAt: time))))
        guard case .committed = result else { throw CoreCollectionFailure.invalidInput }
    }
    func submit(_ command: String) async throws {
        workspace.tasks.commandDraft = command
        #expect(!workspace.tasks.submitCommand())
        await collections.work?.value
        try #require(workspace.tasks.commandDraft.isEmpty)
    }
    func reject(_ command: String) async {
        workspace.tasks.commandDraft = command
        #expect(!workspace.tasks.submitCommand())
        await collections.work?.value
        #expect(workspace.tasks.commandDraft == command)
    }
}

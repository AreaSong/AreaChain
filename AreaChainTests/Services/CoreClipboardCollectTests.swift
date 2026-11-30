import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardCollectTests {
    @Test func partialColdRecoveryAndUnknownFinalUseOnlyTheOriginalBatchAndChildRequests() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let bytes = Data("Ordered shared bytes".utf8)
        let first = try f.base.file("Z first.txt", bytes), second = try f.base.file("A second.txt", bytes)
        try await f.observe([first, second])
        let observation = try #require(f.files.observations.first?.input.observation)
        let source = "/clipboard import-and-collect --observation \(observation) --title \"Exact original\" --mode fixed"
        f.port.failPublicationAt = 2
        f.base.task.session.commandBuffer.text = source
        #expect(!f.workspace.submit(source)); await f.files.work?.value
        let partial = try #require(f.files.rows.first)
        let frozen = try #require(partial.input.collectionRequest)
        #expect(partial.items[0].outcome != nil && partial.items[1].outcome == nil)
        #expect(partial.collection == nil && f.files.canClose)
        #expect(f.base.task.session.commandBuffer.text == source)
        #expect(try f.base.task.store.listCollections(limit: 10).items.isEmpty)
        try FileManager.default.removeItem(at: first); try FileManager.default.removeItem(at: second)
        try f.base.task.store.close()

        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let port = FilesSessionPort(reopened), buffer = CoreCommandBuffer()
        port.loseCollectionReply = true
        let fresh = CoreClipboardFilesSession(port: port, library: f.base.task.library, commandBuffer: buffer, reader: f.reader)
        let retry = "/clipboard file-retry --batch \(partial.input.reference.batch)"
        buffer.text = retry
        try fresh.recover(partial.input.reference, retry: true, command: buffer.capture(retry))
        await fresh.work?.value
        #expect(fresh.rows.first?.input == partial.input && fresh.rows.first?.collection == nil)
        #expect(port.collectionPublications == 1 && buffer.text == retry)
        buffer.text = "Keep newer input"
        try fresh.recover(partial.input.reference, retry: true); await fresh.work?.value
        let saved = try #require(fresh.rows.first?.collection)
        #expect(saved.result.request == frozen && buffer.text == "Keep newer input")
        #expect(port.collectionPublications == 1 && fresh.observations.isEmpty)
        #expect(saved.current.members.map(\.target) == partial.input.members.map { .resource(.fixed($0.resource.content.reference)) })
        let resources = try reopened.listResources(limit: 10), collections = try reopened.listCollections(limit: 10)
        #expect(resources.items.count == 2 && collections.items.count == 1)
    }

    @Test func repeatingTheUnacknowledgedCommandRecoversAndNeverOverwritesTheCurrentCollectionDraft() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let file = try f.base.file("Original.txt", Data([3])); try await f.observe([file])
        let observation = try #require(f.files.observations.first?.input.observation)
        let bad = "/clipboard import-and-collect --observation \(observation) --title \"  \""
        f.base.task.session.commandBuffer.text = bad
        #expect(!f.workspace.submit(bad) && f.files.work == nil && f.files.pending.isEmpty)
        #expect(f.base.task.session.commandBuffer.text == bad)
        let source = "/剪贴板 导入并建集合 --observation \(observation) --title \"Original name\""
        f.port.wrongCollectionReceipt = true
        f.base.task.session.commandBuffer.text = source
        #expect(!f.workspace.submit(source)); await f.files.work?.value
        let input = try #require(f.files.pending.values.first)
        #expect(f.base.task.session.commandBuffer.text == source)
        #expect(!f.workspace.submit(source)); await f.files.work?.value
        let original = try #require(f.files.rows.first?.collection)
        #expect(f.files.rows.first?.input == input && f.port.collectionPublications == 1)
        #expect(f.base.task.session.commandBuffer.text.isEmpty)
        let target = try #require(input.members.first?.resource.metadata.reference.object)
        #expect(original.current.members.map(\.target) == [.resource(.current(target))])
        #expect(!f.workspace.invokeFiles(.openCollection, input: .init(batch: input.reference)))
        let collections = try #require(f.workspace.collections)
        await collections.work?.value
        #expect(f.workspace.navigation.selectedTab == .collections)
        let open = try #require(collections.activeDraft)
        #expect(!f.workspace.invokeCollection(.add, input: .init(target: .reference(original.current.reference.object),
            memberTarget: .resource(.current(target)))))
        await collections.work?.value
        #expect(try f.base.task.store.readCollection(original.current.reference.object) == original.current)
        open.title = "Keep later draft"
        let renamed = try rename(original.current, in: f.base.task.store)
        try f.files.recover(input.reference, retry: true); await f.files.work?.value
        #expect(f.files.rows.first?.collection?.current == renamed)
        #expect(open.title == "Keep later draft" && open.isDirty)
        #expect(f.port.collectionPublications == 1)
    }

    @Test func buttonDraftGenerationIsRetriedAndAnObservedTombstoneCannotReappearAcrossPages() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let file = try f.base.file("Button.txt", Data([4])); try await f.observe([file])
        let observation = try #require(f.files.observations.first?.input.observation)
        f.files.editCollectionDraft(observation, title: "Button scope", mode: .fixed)
        f.port.loseCollectionReply = true
        let form = f.files.collectionDraft(observation)
        let ref = try f.files.retain(observation, collection: form)
        await f.files.work?.value
        #expect(f.files.collectionDraft(observation) == form)
        let retried = try f.files.retain(observation, collection: form)
        #expect(retried == ref)
        f.files.editCollectionDraft(observation, title: "New form", mode: .current)
        await f.files.work?.value
        #expect(f.files.collectionDraft(observation).title == "New form" && f.port.collectionPublications == 1)
        let active = try #require(f.files.rows.first)
        let original = try #require(active.collection)
        let renamed = try rename(original.current, in: f.base.task.store)
        try f.files.recover(ref, retry: true); await f.files.work?.value
        #expect(f.files.rows.first?.collection?.current == renamed)
        f.port.page = .init(items: [active], next: nil)
        try f.files.reload(); await f.files.work?.value
        #expect(f.files.rows.first?.collection?.current == renamed)
        let object = renamed.reference.object
        let deletion = CollectionDeletion(object: object, expectedRevision: renamed.reference.revision,
            newRevision: .fresh(), modifiedAt: renamed.modifiedAt, effectiveAt: renamed.modifiedAt)
        _ = try f.base.task.store.commitCollection(.init(reference: f.base.task.request(), mutation: .delete(deletion)))
        try f.files.recover(ref, retry: true); await f.files.work?.value
        #expect(f.files.rows.first?.collection?.current.isDeleted == true)
        f.port.page = .init(items: [], next: nil)
        try f.files.reload(); await f.files.work?.value
        f.port.page = .init(items: [active], next: nil)
        try f.files.reload(); await f.files.work?.value
        #expect(f.files.rows.isEmpty && f.files.collectionDraft(observation).title == "New form")
        #expect(throws: CoreClipboardFailure.invalidTarget) { try f.files.collectionToOpen(ref) }
    }

    private func rename(_ old: ManualCollectionSnapshot, in store: TemporaryTaskStore) throws -> ManualCollectionSnapshot {
        let object = old.reference.object
        let updated = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()),
            title: "Later name", createdAt: old.createdAt, modifiedAt: old.modifiedAt, members: old.members)
        _ = try store.commitCollection(.init(reference: .init(library: object.library, invocation: .fresh(), request: .fresh()),
            mutation: .replace(updated, expectedRevision: old.reference.revision)))
        return updated
    }

    @Test func previouslyObservedBatchTombstoneAcceptsExternalRestoreWithoutReimportOrDraftReplacement() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let data = Data("Existing original bytes".utf8)
        let source = try f.base.file("Restore batch.txt", data)
        try await f.observe([source])
        let id = try #require(f.files.observations.first?.input.observation)
        let reference = try f.files.retain(id, collection: .init(title: "Restored batch", mode: .fixed))
        await f.files.work?.value
        let original = try #require(f.files.rows.first?.collection)
        let collections = try #require(f.workspace.collections)
        let object = original.current.reference.object
        try collections.open(.reference(object)); await collections.work?.value
        let draft = try #require(collections.activeDraft)
        draft.title = "Keep draft"
        let external = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? external.close() }
        let deletion = CollectionDeletion(object: object, expectedRevision: original.current.reference.revision,
            newRevision: .fresh(), modifiedAt: original.current.modifiedAt, effectiveAt: original.current.modifiedAt)
        _ = try external.commitCollection(.init(reference: f.base.task.request(), mutation: .delete(deletion)))
        try f.files.recover(reference, retry: true); await f.files.work?.value
        let tombstone = try #require(f.files.rows.first?.collection?.current)
        #expect(tombstone.isDeleted)
        try collections.reload(mode: .recycled); await collections.work?.value
        #expect(collections.activeDraft === draft && draft.isDirty)
        let restoration = CollectionRestoration(object: object, expectedRevision: tombstone.reference.revision,
            newRevision: .fresh(), modifiedAt: tombstone.modifiedAt, effectiveAt: tombstone.modifiedAt)
        _ = try external.commitCollection(.init(reference: f.base.task.request(), mutation: .restore(restoration)))
        try FileManager.default.removeItem(at: source)
        try f.files.recover(reference, retry: true); await f.files.work?.value
        let recovered = try #require(f.files.rows.first?.collection)
        #expect(recovered.result == original.result && !recovered.current.isDeleted)
        #expect(recovered.current.members == original.current.members && f.port.collectionPublications == 1)
        let bytes = try external.openResource(recovered.current.members[0].target.reference).bytes
        #expect(bytes == data)
        #expect(!f.workspace.invokeFiles(.openCollection, input: .init(batch: reference)))
        await collections.work?.value
        #expect(collections.items == [recovered.current] && collections.activeDraft === draft)
        #expect(draft.title == "Keep draft" && draft.isDirty)
    }

    @Test func batchPageRejectsMisassociatedProofsWithoutReplacingPriorRows() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let source = try f.base.file("Two batches.txt", Data([2, 3])); try await f.observe([source])
        let observation = try #require(f.files.observations.first?.input.observation)
        for title in ["First batch", "Second batch"] {
            _ = try f.files.retain(observation, collection: .init(title: title, mode: .fixed))
            await f.files.work?.value
        }
        #expect(f.port.collectionPublications == 2)
        let external = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? external.close() }
        try changeBatchCollections(f.files.rows, in: external, restoring: false)
        try f.files.reload(); await f.files.work?.value
        let oldRows = f.files.rows, oldNext = f.files.next
        let tombstones = oldRows.compactMap { $0.collection?.current }
        #expect(tombstones.count == 2 && tombstones.allSatisfy(\.isDeleted))
        try changeBatchCollections(oldRows, in: external, restoring: true)
        let actual = try external.listFileImportBatches(limit: 50, after: nil)
        let input = "/clipboard file-batches", buffer = f.workspace.tasks.commandBuffer
        for reply in [RestorationReplyMode.reversed, .missing, .repeated, .denied] {
            f.port.restorationReply = reply
            let calls = f.port.restorationChecks.count
            buffer.text = input
            try f.files.reload(command: buffer.capture(input)); await f.files.work?.value
            #expect(f.files.rows == oldRows && f.files.next == oldNext && buffer.text == input)
            #expect(f.port.restorationChecks.count == calls + 1 && f.port.restorationChecks.last?.map(\.tombstone) == tombstones)
        }
        f.port.restorationReply = .normal
        try f.files.reload(command: buffer.capture(input)); await f.files.work?.value
        #expect(f.files.rows == actual.items && f.files.next == actual.next && buffer.text.isEmpty)
        #expect(f.port.collectionPublications == 2)
    }

    private func changeBatchCollections(_ rows: [FileImportBatchSnapshot], in store: TemporaryTaskStore, restoring: Bool) throws {
        for row in rows {
            let value = try #require(row.collection?.current), object = value.reference.object
            let change = CollectionDeletion(object: object, expectedRevision: value.reference.revision,
                newRevision: .fresh(), modifiedAt: value.modifiedAt, effectiveAt: value.modifiedAt)
            let request = LocalCollectionRequest(reference: .init(library: object.library, invocation: .fresh(), request: .fresh()),
                mutation: restoring ? .restore(change) : .delete(change))
            let result = try store.commitCollection(request)
            guard case .committed = result else { throw CoreCollectionFailure.invalidInput }
        }
    }
}

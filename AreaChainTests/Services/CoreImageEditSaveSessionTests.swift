import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditSaveSessionTests {
    @Test(arguments: [CoreImageEditSaveMode.newVersion, .copy])
    func explicitTargetAndFormatFreezeTheSubmittedPlanWhileLaterInputAndOriginalFixedBytesRemain(mode: CoreImageEditSaveMode) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let bytes = try fixture.image()
        let source = try await fixture.importFile(fixture.file("image-save.png", bytes), name: "Own image source")
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store))
        try session.open(source.content.reference); await session.work?.value
        try session.append(.rotateClockwise90)
        let draft = try #require(session.activeDraft)
        let submitted = try draft.definition()
        session.commandBuffer.text = "/image save-copy --format png"
        try session.save(mode: mode, format: .png, name: "Explicit copy", command: session.commandBuffer.capture(session.commandBuffer.text))
        try session.append(.redact(.init(rect: .init(x: 0, y: 0, width: 2, height: 2), red: 1, green: 2, blue: 3)))
        session.commandBuffer.text = "later command"
        await session.work?.value
        #expect(session.messageKey == "image.edit.saved" && session.commandBuffer.text == "later command")
        #expect(draft.isDirty && draft.operations.count == 2)
        let journals = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let journal = try #require(journals.items.first)
        #expect(journal.input.definition == submitted && journal.input.encoding == .png)
        let located = try fixture.task.store.readResource(journal.input.target.metadata.reference.object)
        let saved = try #require(located)
        if mode == .newVersion {
            #expect(saved.metadata.reference.object == source.metadata.reference.object && saved.content.reference != source.content.reference)
            #expect(draft.baseline == saved)
            let continuedPlan = try draft.definition()
            try session.save(mode: .newVersion, format: .png); await session.work?.value
            let continuedValue = try fixture.task.store.readResource(source.metadata.reference.object)
            let continued = try #require(continuedValue)
            #expect(session.messageKey == "image.edit.saved" && continued.content.reference != saved.content.reference)
            let continuedOrigin = try fixture.task.store.readImageEditOutput(continued.content.reference)
            #expect(continuedOrigin?.input.definition == continuedPlan)
            #expect(continuedOrigin?.input.definition.source == source.content.reference)
            #expect(!draft.isDirty && draft.baseline == continued)
        } else { #expect(saved.metadata.reference.object != source.metadata.reference.object) }
        let original = try fixture.task.store.openResource(.fixed(source.content.reference))
        #expect(original.bytes == bytes && original.content == source.content)
        let origin = try fixture.task.store.readImageEditOutput(saved.content.reference)
        #expect(origin?.input == journal.input && origin?.request == journal.request)
    }

    @Test func knownPeerMetadataDraftBlocksOnlyUpdatingThatObjectAndDoesNotBlockThisImagesOwnDraftOrACopy() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("peer.png", fixture.image()), name: "Peer metadata source")
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store))
        session.hasConflictingResourceDraft = { $0 == source.metadata.reference.object }
        try session.open(source.content.reference); await session.work?.value
        try session.append(.rotateClockwise90)
        #expect(throws: CoreImageEditSessionFailure.conflictingDraft) { try session.save(mode: .newVersion, format: .png) }
        try session.save(mode: .copy, format: .png, name: "Separate explicit copy"); await session.work?.value
        #expect(session.messageKey == "image.edit.saved")
        let unchanged = try fixture.task.store.readResource(source.metadata.reference.object)
        #expect(unchanged == source)
    }
    @Test func externalMetadataChangeKeepsTheImagesOldCASAndOperationsOnARealRejection() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("external-image.png", fixture.image()), name: "External image source")
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store))
        try session.open(source.content.reference); await session.work?.value
        try session.append(.rotateClockwise90)
        let draft = try #require(session.activeDraft)
        let expectedPlan = try draft.definition()
        let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? external.close() }
        let old = source.metadata
        let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()), name: "External metadata changed",
            notes: old.notes, createdAt: old.createdAt, modifiedAt: .init(.now))
        let reference = CommitRequestRef(library: fixture.task.library, invocation: .fresh(), request: .fresh())
        _ = try external.commitResource(.init(reference: reference, mutation: .edit(.init(metadata: metadata,
            expectedRevision: old.reference.revision, content: source.content))))
        try session.save(mode: .newVersion, format: .png); await session.work?.value
        #expect(session.messageKey == "image.edit.rejected" && draft.baseline == source && draft.isDirty)
        let retainedPlan = try draft.definition()
        let current = try external.readResource(source.metadata.reference.object)
        #expect(retainedPlan == expectedPlan && current?.metadata == metadata && current?.content == source.content)
    }

    @Test func committedReplyLossIsFoundFromTheRealJournalAfterStoreReopenWithoutRenderingOrCreatingAnotherCopy() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let source = try await fixture.importFile(fixture.file("lost-image.png", fixture.image()), name: "Lost image reply source")
        let fault = ImageEditCommittedReplyLoss(fixture.task.store)
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fault))
        try session.open(source.content.reference); await session.work?.value
        try session.append(.rotateClockwise90)
        let originalDraft = try #require(session.activeDraft)
        let submitted = try originalDraft.definition()
        try session.save(mode: .copy, format: .png, name: "Frozen copied pixels"); await session.work?.value
        #expect(session.messageKey == "image.edit.uncertain" && fault.publications == 1)
        let reference = try #require(session.pendingReferences.first)
        let committedValue = try fixture.task.store.readImageEdit(reference)
        let committed = try #require(committedValue)
        #expect(committed.input.definition == submitted && !session.prepareToClose())
        // 这是连接关闭后的已耐久成果恢复，不冒称未render草稿或正常退出恢复已经实现。
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let restored = CoreImageEditSession(resources: reopened, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: reopened), renderer: { _, _, _ in
                throw CoreImageEditSessionFailure.invalidInput
            })
        try restored.listSaved(); await restored.work?.value
        #expect(restored.savedItems.contains { $0.reference == reference && $0.input == committed.input })
        try restored.recover(reference, retry: true); await restored.work?.value
        #expect(restored.messageKey == "image.edit.saved")
        try restored.recover(reference, retry: true); await restored.work?.value
        let resources = try reopened.listResources(limit: 10, after: nil)
        #expect(resources.items.count == 2 && fault.publications == 1)
        let finalValue = try reopened.readImageEdit(reference)
        let final = try #require(finalValue)
        #expect(final.input == committed.input && final.request == committed.request)
    }

}

private final class ImageEditCommittedReplyLoss: ImageEditPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var count = 0
    var publications: Int { lock.lock(); defer { lock.unlock() }; return count }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func prepareImageEdit(_ input: ImageEditPreparationInput, bytes: any ResourceByteSource) throws -> ImageEditPreparation {
        try store.prepareImageEdit(input, bytes: bytes)
    }
    func readImageEdit(_ reference: CommitRequestRef) throws -> ImageEditSnapshot? { try store.readImageEdit(reference) }
    func readImageEditOutput(_ output: ContentVersionRef) throws -> ImageEditSnapshot? { try store.readImageEditOutput(output) }
    func listImageEdits(limit: Int, after: CommitRequestRef?) throws -> ImageEditPage { try store.listImageEdits(limit: limit, after: after) }
    func openImageEditOutput(_ reference: CommitRequestRef) throws -> ResourceVersionRead { try store.openImageEditOutput(reference) }
    func publishImageEdit(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        lock.lock(); count += 1; lock.unlock()
        _ = try store.publishImageEdit(reference)
        throw CoreImageEditPublicationFailure.uncertain
    }
    func resolveImageEdit(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? { try store.resolveImageEdit(reference) }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditAutoDraftTests {
    @Test func guidePrefillDoesNotBecomePartOfAnActiveImageDraft() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("guide-draft.png", fixture.image()), name: "Guide draft")
        let port = ImageDraftReplyLossPort(fixture.task.store)
        let tasks = fixture.task.session
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: tasks.commandBuffer, draftPersistence: .init(port: port))
        let workspace = CoreWorkspaceSession(tasks: tasks, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.searchPort,
            resources: fixture.resources, imageEdits: session)
        try session.open(saved.content.reference)
        await session.work?.value
        try #require(await session.flushDrafts())
        let draft = try #require(session.activeDraft)
        let before = try #require(draft.persisted), writes = port.writes.count
        let entry = try #require(CoreCommandCatalog.entries(registry: workspace.registry, locale: .init(identifier: "en"), input: "")
            .first { CoreImageEditSession.ownsCommandInput($0.prefillText) })
        tasks.commandBuffer.prefillCommand(entry.prefillText)
        #expect(tasks.commandBuffer.text == entry.prefillText && draft.command == before.body.command)
        #expect(port.writes.count == writes && !session.hasDraftPersistenceWork)
        #expect(try fixture.task.store.readImageEditDraft(draft.reference) == before)
        tasks.commandBuffer.text = entry.prefillText
        #expect(draft.command?.text == entry.prefillText)
        try #require(await session.flushDrafts())
        #expect(port.writes.count > writes)
    }

    @Test func ordinaryOperationsAndUnappendedParametersAutomaticallyBecomeDurableBeforeClose() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("automatic-draft.png", fixture.image()), name: "Automatic draft")
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, draftPersistence: .init(port: fixture.task.store))
        try session.open(saved.content.reference); await session.work?.value
        let draft = try #require(session.activeDraft)
        try session.append(.rotateClockwise90)
        draft.setField(.rect, "not parsed yet")
        draft.setField(.text, "/record create DATA ONLY")
        #expect(!session.prepareToClose())
        let completed = await session.flushDrafts()
        #expect(completed && session.prepareToClose())
        let stored = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(stored?.body.definition.operations == [.rotateClockwise90])
        #expect(stored?.body.fields.values[.rect] == "not parsed yet" && stored?.body.fields.values[.text] == "/record create DATA ONLY")
        let outputs = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let records = try fixture.task.store.listRecords(limit: 10, after: nil)
        #expect(outputs.items.isEmpty && records.items.isEmpty)
    }
    @Test func aPublishedVersionCannotCloseUntilItsChangedBaselineAndSavepointAreDurable() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("marker-draft.png", fixture.image()), name: "Published marker draft")
        let port = ImageDraftReplyLossPort(fixture.task.store)
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: port))
        try session.open(saved.content.reference); await session.work?.value
        try session.append(.rotateClockwise90); _ = await session.flushDrafts()
        let draft = try #require(session.activeDraft), generation = draft.generation
        let old = try #require(draft.persisted)
        port.failNextWrite()
        try session.save(mode: .newVersion, format: .png); await session.work?.value
        await session.activeDraftPersistenceWork?.value
        #expect(session.messageKey == "image.edit.saved" && !draft.isDirty && !draft.hasUnacknowledgedInput)
        #expect(draft.generation == generation && draft.baseline.content.reference != saved.content.reference)
        #expect(!draft.isDurable && !session.prepareToClose())
        let oldBody = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(oldBody == old)
        try session.persistDraft(); await session.work?.value
        #expect(draft.isDurable && session.prepareToClose())
        let markerWrites = port.writes.filter { $0.body.baseline == draft.baseline }
        #expect(markerWrites.count == 2 && markerWrites[0] == markerWrites[1])
        let restored = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(restored?.body.baseline == draft.baseline && restored?.body.history.publishedOperations == draft.operations)
    }
    @Test(arguments: [false, true])
    func freshOutputRecoveryRestoresTheExactDurableDraftSavepointAfterThePostcommitMarkerWasNotWritten(externalResourceOnly: Bool) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("crash-marker.png", fixture.image()), name: "Crash marker source")
        let port = ImageDraftReplyLossPort(fixture.task.store)
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: port))
        try session.open(saved.content.reference); await session.work?.value
        try session.append(.rotateClockwise90); _ = await session.flushDrafts()
        let draft = try #require(session.activeDraft), reference = draft.reference
        port.failNextWrite()
        try session.save(mode: .newVersion, format: .png); await session.work?.value
        await session.activeDraftPersistenceWork?.value
        let outputs = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let output = try #require(outputs.items.first)
        #expect(output.input.draftStamp != nil && session.messageKey == "image.edit.saved")
        let currentValue = try fixture.task.store.readResource(saved.metadata.reference.object)
        let current = try #require(currentValue)
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let buffer = CoreCommandBuffer(); buffer.text = "later unrelated command"
        let fresh = CoreImageEditSession(resources: reopened, library: fixture.task.library, commandBuffer: buffer,
            publications: .init(port: reopened), draftPersistence: .init(port: reopened))
        try fresh.restoreDraft(reference); await fresh.work?.value
        let restored = try #require(fresh.activeDraft)
        #expect(restored.baseline == saved && restored.isDirty)
        if externalResourceOnly {
            let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
            defer { try? external.close() }
            let old = current.metadata
            let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()), name: "Only external R3",
                notes: old.notes, createdAt: old.createdAt, modifiedAt: .init(.now))
            _ = try external.commitResource(.init(reference: .init(library: fixture.task.library, invocation: .fresh(), request: .fresh()),
                mutation: .edit(.init(metadata: metadata, expectedRevision: old.reference.revision, content: current.content))))
        }
        try fresh.recover(output.reference, retry: false); await fresh.work?.value
        if externalResourceOnly {
            #expect(fresh.messageKey == "image.edit.savedDraftConflict" && restored.baseline == saved && restored.isDirty)
            let retained = try reopened.readImageEditDraft(reference)
            #expect(retained?.body.baseline == saved && retained?.body.history.publishedOperations.isEmpty == true)
            return
        }
        _ = await fresh.flushDrafts()
        #expect(fresh.messageKey == "image.edit.saved" && restored.baseline == current && !restored.isDirty)
        #expect(restored.source == saved.content.reference && buffer.text == "later unrelated command")
        let persisted = try reopened.readImageEditDraft(reference)
        #expect(persisted?.body.baseline == current && persisted?.body.history.publishedOperations == output.input.definition.operations)
    }
    @Test func anImmediateSaveDurablyBindsTheFrozenABodyBeforeRenderingWhileLaterBRemainsInput() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("reserved-draft.png", fixture.image()), name: "Reserved draft")
        let port = ImageDraftReplyLossPort(fixture.task.store)
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: port))
        try session.open(saved.content.reference); await session.work?.value
        try session.append(.rotateClockwise90)
        let draft = try #require(session.activeDraft)
        let submitted = try draft.submission()
        try session.save(mode: .newVersion, format: .png)
        try session.append(.redact(.init(rect: .init(x: 0, y: 0, width: 2, height: 2), red: 3, green: 4, blue: 5)))
        draft.setField(.text, "later B raw input")
        await session.work?.value; _ = await session.flushDrafts()
        let outputs = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let output = try #require(outputs.items.first), stamp = try #require(output.input.draftStamp)
        #expect(output.input.definition == submitted.definition && stamp.generation == submitted.generation)
        let frozen = port.writes.first { $0.stamp == stamp }
        #expect(frozen?.body.definition == submitted.definition && frozen?.body.generation == submitted.generation)
        #expect(draft.operations.count == 2 && draft.field(.text) == "later B raw input" && draft.isDirty)
        #expect(draft.baseline.content.reference == output.input.target.version && draft.source == saved.content.reference)
    }
    @Test func aLostMarkerReplyCanSettleItsOriginalCandidateBeforeSavingLaterRawAndOperationInput() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("late-marker-reply.png", fixture.image()), name: "Lost marker reply")
        let initialPort = ImageDraftReplyLossPort(fixture.task.store)
        let initial = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: initialPort))
        try initial.open(saved.content.reference); await initial.work?.value
        try initial.append(.rotateClockwise90); _ = await initial.flushDrafts()
        let original = try #require(initial.activeDraft)
        initialPort.failNextWrite()
        try initial.save(mode: .newVersion, format: .png); await initial.work?.value; await initial.activeDraftPersistenceWork?.value
        let outputs = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let output = try #require(outputs.items.first)
        try fixture.task.store.close()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? store.close() }
        let port = ImageDraftReplyLossPort(store), buffer = CoreCommandBuffer(), barrier = CoreSearchBarrier()
        defer { barrier.release() }
        let fresh = CoreImageEditSession(resources: store, library: fixture.task.library, commandBuffer: buffer,
            publications: .init(port: store), draftPersistence: .init(port: port))
        try fresh.restoreDraft(original.reference); await fresh.work?.value
        let draft = try #require(fresh.activeDraft)
        port.loseNextReply(after: barrier)
        try fresh.recover(output.reference, retry: false); try await barrier.wait()
        try fresh.append(.redact(.init(rect: .init(x: 0, y: 0, width: 2, height: 2), red: 5, green: 6, blue: 7)))
        draft.setField(.text, "later C text")
        buffer.text = "/image crop --rect incomplete C"; fresh.captureCommandInput()
        barrier.release(); await fresh.work?.value; await fresh.activeDraftPersistenceWork?.value
        #expect(!fresh.prepareToClose() && draft.field(.text) == "later C text" && draft.operations.count == 2)
        #expect(throws: CoreImageEditSessionFailure.pending) { try fresh.save(mode: .newVersion, format: .png) }
        try fresh.recover(output.reference, retry: false); await fresh.work?.value
        _ = await fresh.flushDrafts()
        #expect(fresh.prepareToClose() && draft.isDurable && draft.field(.text) == "later C text" && draft.operations.count == 2)
        #expect(buffer.text == "/image crop --rect incomplete C" && draft.command?.text == buffer.text)
        let marker = port.writes.filter { $0.body.history.publishedOperations == [.rotateClockwise90] && $0.body.definition.operations.count == 1 }
        #expect(marker.count == 1)
        let persisted = try store.readImageEditDraft(draft.reference)
        #expect(persisted?.body.fields.values[.text] == "later C text" && persisted?.body.definition.operations.count == 2)
        let before = try store.listResources(limit: 10, after: nil); #expect(before.items.count == 1)
        try fresh.save(mode: .newVersion, format: .png); await fresh.work?.value; _ = await fresh.flushDrafts()
        #expect(fresh.messageKey == "image.edit.saved" && fresh.prepareToClose())
    }
    @Test func draftReplyLossRetainsTheOriginalWriteAndLaterInputUntilExplicitRetryFlushesBoth() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("unknown-draft.png", fixture.image()), name: "Unknown draft")
        let port = ImageDraftReplyLossPort(fixture.task.store)
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, draftPersistence: .init(port: port))
        try session.open(saved.content.reference); await session.work?.value
        _ = await session.flushDrafts()
        let draft = try #require(session.activeDraft)
        port.loseNextReply()
        draft.setField(.text, "submitted B")
        let failed = await session.flushDrafts()
        #expect(!failed && !session.prepareToClose() && draft.field(.text) == "submitted B")
        let persistedUnknown = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(persistedUnknown?.body.fields.values[.text] == "submitted B")
        draft.setField(.text, "later C")
        try session.persistDraft(); await session.work?.value
        #expect(draft.isDurable && draft.field(.text) == "later C" && session.prepareToClose())
        let writes = port.writes
        let submitted = writes.filter { $0.body.fields.values[.text] == "submitted B" }
        #expect(submitted.count == 2 && submitted[0] == submitted[1])
        let current = try fixture.task.store.readImageEditDraft(draft.reference)
        #expect(current?.body.fields.values[.text] == "later C")
    }
}

private final class ImageDraftReplyLossPort: ImageEditDraftPersistencePort, @unchecked Sendable {
    let store: TemporaryTaskStore
    private let lock = NSLock()
    private var lose = false
    private var fail = false
    private var replyBarrier: CoreSearchBarrier?
    private var recorded: [ImageEditDraftSnapshot] = []
    init(_ store: TemporaryTaskStore) { self.store = store }
    var writes: [ImageEditDraftSnapshot] { lock.withLock { recorded } }
    func failNextWrite() { lock.withLock { fail = true } }
    func loseNextReply(after barrier: CoreSearchBarrier? = nil) { lock.withLock { lose = true; replyBarrier = barrier } }
    func saveImageEditDraft(_ snapshot: ImageEditDraftSnapshot, expectedRevision: ImageEditDraftRevision?) throws -> ImageEditDraftWriteOutcome {
        let flags = lock.withLock {
            recorded.append(snapshot); let value = (lose, fail, replyBarrier)
            lose = false; fail = false; replyBarrier = nil; return value
        }
        if flags.1 { throw CocoaError(.fileWriteUnknown) }
        let outcome = try store.saveImageEditDraft(snapshot, expectedRevision: expectedRevision)
        if flags.0 { flags.2?.pause(); throw CocoaError(.fileWriteUnknown) }
        return outcome
    }
    func readImageEditDraft(_ reference: ImageEditDraftRef) throws -> ImageEditDraftSnapshot? { try store.readImageEditDraft(reference) }
    func listImageEditDrafts(limit: Int, after: ImageEditDraftID?) throws -> ImageEditDraftPage { try store.listImageEditDrafts(limit: limit, after: after) }
    func removeImageEditDraft(_ request: ImageEditDraftRemoval) throws -> ImageEditDraftRemovalOutcome { try store.removeImageEditDraft(request) }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditMarkerRecoveryTests {
    @Test(arguments: ["late", "resourceAndDraft", "otherDraft", "markerMismatch", "cas"])
    func laterDurableInputRequiresExplicitAdoptionAndExternalResourceChangesRejectIt(mode: String) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let (source, output, committed, reference) = try await interruptedOutput(fixture)
        var expectedResource = committed
        if mode == "resourceAndDraft" { expectedResource = try changeExternally(fixture, committed: committed, reference: reference) }
        let storedValue = try fixture.task.store.readImageEditDraft(reference)
        let storedB = try #require(storedValue)
        #expect(storedB.body.fields.values[.text] == (mode == "resourceAndDraft" ? "external C text" : "later B text /task create DATA"))
        let restoreReference = try specialDraft(mode, fixture: fixture, stored: storedB, output: output)
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let buffer = fixture.task.session.commandBuffer
        let freshPort = ImageMarkerFailurePort(reopened)
        let fresh = CoreImageEditSession(resources: reopened, library: fixture.task.library, commandBuffer: buffer,
            publications: .init(port: reopened), draftPersistence: .init(port: freshPort))
        let records = try CoreRecordSession(port: reopened, library: fixture.task.library, commandBuffer: buffer)
        let resources = CoreResourceSession(port: reopened, library: fixture.task.library, commandBuffer: buffer)
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: records, objects: reopened,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: resources, imageEdits: fresh)
        try fresh.restoreDraft(restoreReference); await fresh.work?.value; await workspace.resourcePreviewWork?.value
        let restored = try #require(fresh.activeDraft)
        let planB = try restored.definition(), fieldsB = restored.fields
        try fresh.recover(output.reference, retry: false); await fresh.work?.value
        #expect(fresh.messageKey == "image.edit.savedDraftConflict" && restored.baseline == source)
        #expect(restored.fields == fieldsB && restored.operations == planB.operations)
        let adopt = "/image adopt-output --request \(output.reference.request.rawValue.uuidString) --invocation \(output.reference.invocation.rawValue.uuidString)"
        if mode == "cas" {
            let root = fixture.task.root, library = fixture.task.library
            freshPort.beforeNextWrite { try Self.changeAtCAS(root: root, library: library, reference: reference) }
        }
        buffer.text = adopt; #expect(!fixture.task.session.submitCommand()); await fresh.work?.value
        #expect(restored.fields == fieldsB && restored.operations == planB.operations && restored.source == source.content.reference)
        if mode != "late" {
            #expect(fresh.messageKey == "image.edit.draft.conflict" && restored.baseline == source && buffer.text == adopt)
            if mode == "cas" {
                let before = try restored.body()
                try fresh.save(mode: .newVersion, format: .png); await fresh.work?.value
                #expect(fresh.messageKey == "image.edit.rejected" && restored.baseline == source)
                let after = try restored.body(); #expect(after.history == before.history)
                let external = try reopened.readImageEditDraft(reference)
                #expect(external?.body.fields.values[.text] == "CAS external C")
                return
            }
            buffer.text = "/image save-copy --name \"Explicit conflict copy\""
            #expect(!fixture.task.session.submitCommand()); await fresh.work?.value
            #expect(fresh.messageKey == "image.edit.saved")
            let unchanged = try reopened.readResource(source.metadata.reference.object)
            #expect(unchanged == expectedResource)
        } else {
            #expect(fresh.messageKey == "image.edit.baselineAdopted" && restored.baseline == committed)
            buffer.text = "/image save"
            #expect(!fixture.task.session.submitCommand()); await fresh.work?.value
            _ = await fresh.flushDrafts()
            #expect(fresh.messageKey == "image.edit.saved" && !restored.isDirty)
            let latestValue = try reopened.readResource(source.metadata.reference.object)
            let latest = try #require(latestValue)
            let origin = try reopened.readImageEditOutput(latest.content.reference)
            #expect(origin?.input.definition == planB && origin?.input.definition.source == source.content.reference)
            let baseline = restored.baseline, published = try restored.body().history
            try fresh.recover(output.reference, retry: false); await fresh.work?.value
            let retained = try restored.body()
            #expect(restored.baseline == baseline && retained.history == published && restored.fields == fieldsB)
        }
    }
    private func interruptedOutput(_ fixture: CoreResourceWorkspaceFixture) async throws
        -> (ResourceSnapshot, ImageEditSnapshot, ResourceSnapshot, ImageEditDraftRef) {
        let source = try await fixture.importFile(fixture.file("late-marker.png", fixture.image()), name: "Late marker input")
        let port = ImageMarkerFailurePort(fixture.task.store), barrier = CoreSearchBarrier()
        defer { barrier.release() }
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: .init(port: fixture.task.store),
            draftPersistence: .init(port: port), renderer: { plan, input, budget in
                barrier.pause(); return try CoreImageEditRenderer().render(plan, input: input, budget: budget)
            })
        try session.open(source.content.reference); await session.work?.value
        try session.append(.rotateClockwise90); _ = await session.flushDrafts()
        let draft = try #require(session.activeDraft), reference = draft.reference
        try session.save(mode: .newVersion, format: .png); try await barrier.wait()
        try session.append(.redact(.init(rect: .init(x: 0, y: 0, width: 2, height: 2), red: 11, green: 22, blue: 33)))
        draft.setField(.text, "later B text /task create DATA")
        _ = await session.flushDrafts()
        port.failNext(); barrier.release(); await session.work?.value; await session.activeDraftPersistenceWork?.value
        let outputs = try fixture.task.store.listImageEdits(limit: 10, after: nil)
        let output = try #require(outputs.items.first)
        let committedValue = try fixture.task.store.readResource(source.metadata.reference.object)
        let committed = try #require(committedValue)
        return (source, output, committed, reference)
    }
    private func specialDraft(_ mode: String, fixture: CoreResourceWorkspaceFixture, stored: ImageEditDraftSnapshot,
                              output: ImageEditSnapshot) throws -> ImageEditDraftRef {
        guard mode == "otherDraft" || mode == "markerMismatch" else { return stored.reference }
        let reference = mode == "otherDraft" ? ImageEditDraftRef(library: fixture.task.library, draft: .fresh()) : stored.reference
        let stamp = try #require(output.input.draftStamp)
        let body: ImageEditDraftBody
        if mode == "markerMismatch" {
            body = try .init(baseline: stored.body.baseline, definition: stored.body.definition,
                history: .init(publishedOperations: [], undoOperations: stored.body.history.undoOperations,
                    redoOperations: stored.body.history.redoOperations), generation: UUID(), publishedGeneration: stamp.generation,
                fields: stored.body.fields, command: stored.body.command)
        } else { body = stored.body }
        let value = try ImageEditDraftSnapshot(reference: reference, revision: .fresh(), body: body)
        let result = try fixture.task.store.saveImageEditDraft(value, expectedRevision: mode == "otherDraft" ? nil : stored.revision)
        guard case .saved = result else { throw CoreImageEditDraftFailure.invalidInput }
        return reference
    }
    nonisolated private static func changeAtCAS(root: URL, library: LibraryID, reference: ImageEditDraftRef) throws {
        let external = try TemporaryTaskStore(temporaryRoot: root, scope: .init(library: library))
        defer { try? external.close() }
        guard let prior = try external.readImageEditDraft(reference) else { throw CoreImageEditDraftFailure.invalidInput }
        var fields = prior.body.fields.values; fields[.text] = "CAS external C"
        let body = try ImageEditDraftBody(baseline: prior.body.baseline, definition: prior.body.definition,
            history: prior.body.history, generation: UUID(), publishedGeneration: prior.body.publishedGeneration,
            fields: .init(fields), command: prior.body.command)
        let value = try ImageEditDraftSnapshot(reference: reference, revision: .fresh(), body: body)
        guard case .saved = try external.saveImageEditDraft(value, expectedRevision: prior.revision) else {
            throw CoreImageEditDraftFailure.invalidInput
        }
    }
    private func changeExternally(_ fixture: CoreResourceWorkspaceFixture, committed: ResourceSnapshot,
                                  reference: ImageEditDraftRef) throws -> ResourceSnapshot {
        let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? external.close() }
        let old = committed.metadata
        let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()),
            name: "External R3", notes: old.notes, createdAt: old.createdAt, modifiedAt: .init(.now))
        let request = LocalResourceRequest(reference: .init(library: fixture.task.library, invocation: .fresh(), request: .fresh()),
            mutation: .edit(.init(metadata: metadata, expectedRevision: old.reference.revision, content: committed.content)))
        _ = try external.commitResource(request)
        let changed = try external.readResource(committed.metadata.reference.object)
        let expectedResource = try #require(changed)
        let priorValue = try external.readImageEditDraft(reference)
        let prior = try #require(priorValue)
        var fields = prior.body.fields.values; fields[.text] = "external C text"
        let body = try ImageEditDraftBody(baseline: prior.body.baseline, definition: prior.body.definition,
            history: prior.body.history, generation: UUID(), publishedGeneration: prior.body.publishedGeneration,
            fields: .init(fields), command: prior.body.command)
        let current = try ImageEditDraftSnapshot(reference: reference, revision: .fresh(), body: body)
        let outcome = try external.saveImageEditDraft(current, expectedRevision: prior.revision)
        guard case .saved = outcome else { throw CoreImageEditDraftFailure.invalidInput }
        return expectedResource
    }

}

private final class ImageMarkerFailurePort: ImageEditDraftPersistencePort, @unchecked Sendable {
    let store: TemporaryTaskStore
    private let lock = NSLock()
    private var shouldFail = false
    private var hook: (@Sendable () throws -> Void)?
    func beforeNextWrite(_ action: @escaping @Sendable () throws -> Void) { lock.withLock { hook = action } }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func failNext() { lock.withLock { shouldFail = true } }
    func saveImageEditDraft(_ snapshot: ImageEditDraftSnapshot, expectedRevision: ImageEditDraftRevision?) throws -> ImageEditDraftWriteOutcome {
        let fail = lock.withLock { let value = shouldFail; shouldFail = false; return value }
        if fail { throw CocoaError(.fileWriteUnknown) }
        let callback = lock.withLock { let value = hook; hook = nil; return value }
        try callback?()
        return try store.saveImageEditDraft(snapshot, expectedRevision: expectedRevision)
    }
    func readImageEditDraft(_ reference: ImageEditDraftRef) throws -> ImageEditDraftSnapshot? { try store.readImageEditDraft(reference) }
    func listImageEditDrafts(limit: Int, after: ImageEditDraftID?) throws -> ImageEditDraftPage { try store.listImageEditDrafts(limit: limit, after: after) }
    func removeImageEditDraft(_ request: ImageEditDraftRemoval) throws -> ImageEditDraftRemovalOutcome { try store.removeImageEditDraft(request) }
}

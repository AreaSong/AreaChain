import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreResourceSessionTests {
    @Test func importPublishesOnlyAfterCommitAndOpensVerifiedContent() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        try f.select("own text", name: "合成资源", notes: "own note")
        #expect(await f.session.saveCreator())
        let saved = try #require(f.session.items.first)
        #expect(saved.metadata.name == "合成资源" && saved.metadata.notes == "own note")
        #expect(saved.metadata.createdAt == (try Instant(f.clock.date)))
        #expect(saved.metadata.createdAt == saved.metadata.modifiedAt)
        #expect(f.clock.reads == 1)
        #expect(f.port.stageObservedUnpublished == [true])
        #expect(f.session.pendingReferences.isEmpty && !f.session.creator.isDirty)
        let read = try await f.session.openContent(.current(saved.metadata.reference.object))
        #expect(read.bytes == Data("own text".utf8))
        guard case .text(let text) = try CoreResourcePreviewDecoder().decode(read) else {
            Issue.record("应使用资源自己的已验证字节"); return
        }
        #expect(text == "own text")
        #expect(!f.port.performedByteIOOnMainThread)
    }

    @Test func identicalBytesCreateDistinctObjectsAndOneManagedBlob() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        for name in ["First", "Second"] {
            try f.select("identical own bytes", name: name)
            #expect(await f.session.saveCreator())
        }
        let values = try f.store.listResources(limit: 10).items
        #expect(values.count == 2)
        let first = try #require(values.first), second = try #require(values.last)
        #expect(first.metadata.reference.object != second.metadata.reference.object)
        #expect(first.content.reference != second.content.reference)
        #expect(first.content.digest == second.content.digest)
        let files = try #require(FileManager.default.enumerator(at: f.root, includingPropertiesForKeys: nil))
        let blobs = files.compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasPrefix("blob-") }
        #expect(blobs.count == 1)
    }

    @Test func metadataEditAndNoChangeUseOriginalContentWithoutRestaging() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let original = try await f.seed()
        #expect(f.session.open(original.metadata.reference.object))
        let draft = try #require(f.session.activeDraft)
        #expect(await f.session.save(draft))
        #expect(draft.baseline == original)
        #expect(f.port.stages.count == 1)
        draft.name = "Renamed"; draft.notes = "new own note"
        f.clock.date += 100
        #expect(await f.session.save(draft))
        let saved = try #require(try f.store.readResource(original.metadata.reference.object))
        #expect(saved.metadata.name == "Renamed" && saved.metadata.notes == "new own note")
        #expect(saved.metadata.createdAt == original.metadata.createdAt)
        #expect(saved.metadata.reference.revision != original.metadata.reference.revision)
        #expect(saved.content == original.content && f.port.stages.count == 1)
    }

    @Test func commitFailureRetainsRequestAndSourceAndRetriesWithoutNewStageOrClockRead() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        try f.select("pending bytes", name: "Frozen", notes: "before")
        f.port.next = .notWritten
        #expect(!(await f.session.saveCreator()))
        let object = try #require(f.session.pendingReferences.first)
        let metadata = try #require(f.session.pendingMetadata(object))
        let request = try #require(f.port.requests.first)
        #expect(try f.store.readResource(object) == nil)
        let url = try #require(try FileManager.default.contentsOfDirectory(at: f.sources, includingPropertiesForKeys: nil).first)
        let source = try #require(f.session.creator.source?.bytes as? CoreResourceFileSource)
        let writer = try FileHandle(forWritingTo: url)
        try writer.write(contentsOf: Data("changed outside source".utf8)); try writer.close()
        #expect(throws: CoreResourceSourceError.changed) { try source.read(offset: 0, maximumByteCount: 4) }
        f.clock.date += 1000
        #expect(await f.session.resolve(object))
        #expect(f.session.pendingReferences == [object])
        #expect(f.session.messageKey == "core.tasks.notRecorded")
        #expect(!f.session.canAbandonPending(object))
        #expect(!f.session.abandonPending(object) && !f.session.discardCreator())
        #expect(await f.session.retry(object))
        #expect(f.port.requests == [request, request])
        #expect(f.port.stages.count == 1 && f.clock.reads == 1)
        #expect(try f.store.readResource(object)?.metadata == metadata)
        #expect(try await f.session.openContent(.current(object)).bytes == Data("pending bytes".utf8))
        #expect(f.port.resolutions.allSatisfy { $0 == request.reference })
    }

    @Test func delayedReceiptDoesNotRebaseOrDropLaterMetadataDraftAfterAnotherConnectionRecycles() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let original = try await f.seed(), object = original.metadata.reference.object
        try #require(f.session.open(object))
        let draft = try #require(f.session.activeDraft)
        draft.notes = "Frozen submitted text"
        f.port.next = .lostReply
        #expect(!(await f.session.save(draft)))
        draft.notes = "Later retained text"
        let peer = try TemporaryTaskStore(temporaryRoot: f.root, scope: .init(library: f.library))
        defer { try? peer.close() }
        let saved = try #require(try peer.readResource(object))
        func change(_ input: ResourceSnapshot, recycled: Bool) throws -> ResourceSnapshot {
            let edit = ResourceStatusEdit(expected: input.metadata.reference, newRevision: .fresh(),
                modifiedAt: input.metadata.modifiedAt, recycled: recycled, effectiveAt: input.metadata.modifiedAt)
            let reference = CommitRequestRef(library: f.library, invocation: .fresh(), request: .fresh())
            guard case .committed(let receipt) = try peer.commitResource(.init(reference: reference, mutation: .setRecycled(edit))) else {
                throw CoreResourceFailure.rejected
            }
            return receipt.output
        }
        let tombstone = try change(saved, recycled: true)
        f.buffer.text = "Later command text"
        #expect(await f.session.resolve(object))
        #expect(f.session.pendingReferences.isEmpty && f.session.activeDraft == nil && f.session.items.isEmpty)
        #expect(f.session.heldDrafts.contains(object) && f.session.drafts[object] === draft)
        #expect(draft.baseline == original && draft.notes == "Later retained text")
        #expect(f.buffer.text == "Later command text" && !f.session.prepareToClose())
        let restored = try change(tombstone, recycled: false)
        #expect(!f.session.open(object))
        draft.notes = original.metadata.notes
        #expect(!draft.isDirty && f.session.cleanDraftStamp(object) == nil)
        let held = CoreResourceCleanDraftStamp(object: object, id: draft.id, generation: draft.generation)
        _ = f.session.synchronizeCleanDraft(held)
        #expect(f.session.drafts[object] === draft && draft.baseline == original && f.session.heldDrafts.contains(object))
        #expect(f.session.discard(object) && f.session.open(object))
        #expect(f.session.activeDraft?.baseline == restored)
    }

    @Test func lostReplyCannotClearNewCreatorOrSameTextRetypedCommand() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        try f.select("submitted bytes", name: "Before")
        let source = "/resource import own.txt"
        f.buffer.text = source
        let command = f.buffer.capture(source)
        f.port.next = .lostReply
        #expect(!(await f.session.saveCreator(command: command)))
        let object = try #require(f.session.pendingReferences.first)
        #expect(!f.session.canAbandonPending(object))
        #expect(!f.session.abandonPending(object) && !f.session.discardCreator())
        #expect(try f.store.readResource(object)?.metadata.name == "Before")
        f.session.creator.name = "Later"; f.session.creator.notes = "later input"
        f.buffer.text = ""; f.buffer.text = source
        #expect(await f.session.resolve(object))
        #expect(f.session.creator.name == "Later" && f.session.creator.notes == "later input")
        #expect(f.buffer.text == source && f.session.pendingReferences.isEmpty)
        #expect(try f.store.listResources(limit: 10).items.count == 1)
    }

    @Test func failedStageRetainsOriginalIdentityAndMetadataForRetry() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        try f.select("own bytes", name: "Frozen")
        f.port.next = .stageFailure
        #expect(!(await f.session.saveCreator()))
        let object = try #require(f.session.pendingReferences.first)
        #expect(f.session.canAbandonPending(object))
        let reference = try #require(f.session.pendingRequest(object))
        let first = try #require(f.port.stages.first)
        f.session.creator.name = "Later"; f.clock.date += 1000
        #expect(await f.session.retry(object))
        #expect(f.port.stages.count == 2 && f.port.stages.allSatisfy { $0 == first })
        #expect(f.port.requests.first?.reference == reference && f.clock.reads == 1)
        #expect(try f.store.readResource(object)?.metadata.name == "Frozen")
        #expect(f.session.creator.name == "Later")
    }

    @Test func replacementMapsCurrentAndFixedVersionsAndRetainsLaterEditInput() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let original = try await f.seed()
        let object = original.metadata.reference.object
        #expect(f.session.open(object))
        let draft = try #require(f.session.activeDraft)
        draft.source = try f.file("replacement", name: "replacement.txt")
        draft.name = "Replacement"
        f.port.next = .lostReply
        #expect(!(await f.session.save(draft)))
        draft.name = "Later input"
        #expect(await f.session.retry(object))
        #expect(draft.name == "Later input" && draft.isDirty)
        #expect(draft.source == nil)
        let current = try await f.session.openContent(.current(object))
        let fixed = try await f.session.openContent(.fixed(original.content.reference))
        #expect(current.bytes == Data("replacement".utf8) && fixed.bytes == Data("initial own bytes".utf8))
        #expect(current.content.reference != fixed.content.reference)
        #expect(fixed.snapshot == current.snapshot)
    }

    @Test func largeStreamIsVerifiedWithoutTreatingNilInlineBytesAsEmpty() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let url = f.sources.appendingPathComponent("large.bin")
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        let count = ResourceStageInput.maximumInlineByteCount + 1
        try handle.truncate(atOffset: UInt64(count)); try handle.close()
        f.session.creator.name = "Large"
        f.session.creator.source = CoreResourceImportSource(try CoreResourceSourceReader(root: f.sources).open(url))
        #expect(await f.session.saveCreator())
        let saved = try #require(f.session.items.first)
        let opened = try await f.session.openContent(.current(saved.metadata.reference.object))
        #expect(opened.bytes == nil && opened.content.byteCount == count)
        guard case .metadataOnly = try CoreResourcePreviewDecoder().decode(opened) else {
            Issue.record("超内联预算的已校验字节只提供元数据能力"); return
        }
        #expect(!f.port.performedByteIOOnMainThread)
    }

    @Test func privateIntentRejectsBeforeStageAndPreservesInput() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        try f.select("ordinary source", name: "Private unsupported")
        #expect(!(await f.session.saveCreator(protection: .private)))
        #expect(f.port.stages.isEmpty && f.port.requests.isEmpty && f.session.pendingReferences.isEmpty)
        #expect(f.session.creator.name == "Private unsupported" && f.session.creator.source != nil)
    }

    @Test func inFlightStageCannotBeResolvedRetriedOrSubmittedTwice() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let barrier = ResourceStageBarrier(); defer { barrier.release() }
        f.port.blockStage(barrier)
        try f.select("own bytes", name: "One request")
        let task = Task { await f.session.saveCreator() }
        for _ in 0..<1000 {
            if barrier.entered { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(barrier.entered)
        let object = try #require(f.session.pendingReferences.first)
        #expect(!(await f.session.resolve(object)))
        #expect(!(await f.session.retry(object)))
        #expect(!(await f.session.saveCreator()))
        #expect(!f.session.canAbandonPending(object))
        #expect(!f.session.abandonPending(object) && !f.session.discardCreator())
        barrier.release()
        #expect(await task.value)
        #expect(f.port.stages.count == 1 && f.port.requests.count == 1)
        #expect(f.clock.reads == 1 && f.session.pendingReferences.isEmpty)
    }

    @Test func actualCASRejectionPreservesDraftAndAllowsExplicitDiscardThenReopen() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let original = try await f.seed(), object = original.metadata.reference.object
        #expect(f.session.open(object))
        let draft = try #require(f.session.activeDraft)
        draft.name = "unsaved own name"; draft.notes = "unsaved own note"
        let other = try TemporaryTaskStore(temporaryRoot: f.root, scope: .init(library: f.library))
        defer { try? other.close() }
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "External",
            notes: "external own note", createdAt: original.metadata.createdAt, modifiedAt: Instant(f.clock.date + 100))
        let request = LocalResourceRequest(reference: .init(library: f.library, invocation: .fresh(), request: .fresh()),
            mutation: .edit(.init(metadata: metadata, expectedRevision: original.metadata.reference.revision, content: original.content)))
        guard case .committed = try other.commitResource(request) else { Issue.record("外连接应真实提交"); return }
        #expect(!(await f.session.save(draft)))
        #expect(f.session.messageKey == "core.tasks.conflict" && f.session.pendingReferences.isEmpty)
        #expect(f.session.activeDraft === draft && draft.baseline == original)
        #expect(draft.name == "unsaved own name" && draft.notes == "unsaved own note" && draft.isDirty)
        #expect(!f.session.prepareToClose())
        #expect(f.session.discard(object))
        #expect(f.session.prepareToClose())
        #expect(f.session.open(object))
        #expect(f.session.activeDraft?.baseline.metadata == metadata)
        f.session.activeDraft?.name = "Recovered edit"
        #expect(await f.session.save(try #require(f.session.activeDraft)))
        #expect(try other.readResource(object)?.metadata.name == "Recovered edit")
    }

    @Test func actualSourceChangeBeforeStageCanBeAbandonedAndReplacedWithoutPublishing() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let url = f.sources.appendingPathComponent("changing.txt")
        try Data("AAAA".utf8).write(to: url)
        let source = try CoreResourceSourceReader(root: f.sources).open(url)
        f.session.creator.source = CoreResourceImportSource(source)
        f.session.creator.name = "Retained own name"; f.session.creator.notes = "Retained own note"
        let writer = try FileHandle(forWritingTo: url)
        try writer.write(contentsOf: Data("BBBB".utf8)); try writer.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        #expect(throws: CoreResourceSourceError.changed) { try source.read(offset: 0, maximumByteCount: 4) }
        #expect(!(await f.session.saveCreator()))
        let object = try #require(f.session.pendingReferences.first)
        let request = try #require(f.session.pendingRequest(object))
        #expect(f.session.canAbandonPending(object) && f.port.requests.isEmpty)
        #expect(try f.store.resolveResource(request) == nil && f.store.readResource(object) == nil)
        #expect(!f.session.prepareToClose())
        #expect(f.session.abandonPending(object) && f.session.pendingReferences.isEmpty)
        #expect(f.session.creator.name == "Retained own name" && f.session.creator.notes == "Retained own note")
        f.session.creator.source = try f.file("replacement bytes")
        #expect(await f.session.saveCreator())
        let saved = try #require(f.session.items.first)
        #expect(saved.metadata.reference.object != object && saved.metadata.name == "Retained own name")
        #expect(try await f.session.openContent(.current(saved.metadata.reference.object)).bytes == Data("replacement bytes".utf8))
        #expect(f.session.prepareToClose())
        f.session.creator.source = CoreResourceImportSource(source)
        f.session.creator.name = "Discard changed source"
        #expect(!(await f.session.saveCreator()))
        #expect(f.session.discardCreator() && f.session.prepareToClose())
        #expect(try f.store.listResources(limit: 10).items.count == 1)
    }

    @Test func synchronousCreatorPreparationFreezesInputAndOnlyItsHandleCanFinishOnce() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        try f.select("submitted bytes", name: "Submitted", notes: "submitted note")
        f.buffer.text = "/resource draft-save"
        let command = f.buffer.capture(f.buffer.text)
        let operation = try f.session.beginSaveCreator(command: command)
        let frozen = try #require(f.session.pendingMetadata(operation.object))
        f.session.creator.name = "Later"; f.session.creator.notes = "later note"
        let later = try f.file("later bytes")
        f.session.creator.source = later
        f.buffer.text = ""; f.buffer.text = command.source
        f.clock.date += 1000
        #expect(throws: CoreResourceFailure.unresolvedRequest) { try f.session.beginSaveCreator() }
        #expect(!f.session.canAbandonPending(operation.object) && !f.session.discardCreator())
        let wrong = CoreResourceSaveOperation(object: operation.object,
            request: .init(library: f.library, invocation: .fresh(), request: .fresh()))
        #expect(!(await f.session.finishSave(wrong)))
        #expect(await f.session.finishSave(operation))
        #expect(!(await f.session.finishSave(operation)))
        let saved = try #require(try f.store.readResource(operation.object))
        #expect(saved.metadata == frozen && saved.metadata.name == "Submitted" && saved.metadata.notes == "submitted note")
        #expect(try await f.session.openContent(.current(operation.object)).bytes == Data("submitted bytes".utf8))
        #expect(f.session.creator.name == "Later" && f.session.creator.notes == "later note")
        #expect(f.session.creator.source?.id == later.id && f.buffer.text == command.source)
        #expect(f.clock.reads == 1 && f.port.requests.count == 1 && f.port.stages.count == 1)
    }

    @Test func synchronousEditorPreparationRetainsLaterFieldsAndCannotFinishANewerRequest() async throws {
        let f = try ResourceSessionFixture(); defer { f.close() }
        let original = try await f.seed(), object = original.metadata.reference.object
        #expect(f.session.open(object))
        let draft = try #require(f.session.activeDraft)
        draft.name = "Submitted edit"; draft.notes = "submitted note"
        draft.source = try f.file("submitted replacement")
        let operation = try f.session.beginSave(draft)
        let frozen = try #require(f.session.pendingMetadata(object))
        draft.name = "Later edit"; draft.notes = "later note"
        let later = try f.file("later replacement"); draft.source = later
        #expect(throws: CoreResourceFailure.unresolvedRequest) { try f.session.beginSave(draft) }
        #expect(await f.session.finishSave(operation))
        #expect(draft.baseline.metadata == frozen)
        #expect(draft.name == "Later edit" && draft.notes == "later note" && draft.source?.id == later.id)
        #expect(try await f.session.openContent(.current(object)).bytes == Data("submitted replacement".utf8))
        let next = try f.session.beginSave(draft)
        #expect(!(await f.session.finishSave(operation)))
        #expect(!f.session.canAbandonPending(object) && !f.session.discard(object))
        #expect(await f.session.finishSave(next))
        #expect(try f.store.readResource(object)?.metadata.name == "Later edit")
        #expect(try await f.session.openContent(.current(object)).bytes == Data("later replacement".utf8))
        #expect(f.port.requests.count == 3 && f.port.stages.count == 3)
    }
}

final class ResourceStageBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var released = false
    var entered: Bool { condition.lock(); defer { condition.unlock() }; return started }
    func wait() {
        condition.lock(); defer { condition.unlock() }
        started = true
        while !released { condition.wait() }
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
}

@MainActor final class ResourceSessionClock {
    var date = Date(timeIntervalSince1970: 1_795_000_000)
    private(set) var reads = 0
    func now() -> Date { reads += 1; return date }
}

@MainActor final class ResourceSessionFixture {
    let root: URL
    let sources: URL
    let library = LibraryID.fresh()
    let store: TemporaryTaskStore
    let port: ResourceSessionFaultPort
    let session: CoreResourceSession
    let buffer = CoreCommandBuffer()
    let clock = ResourceSessionClock()
    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AreaChain-ResourceSession-" + UUID().uuidString)
        sources = root.appendingPathComponent("sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        store = try TemporaryTaskStore(temporaryRoot: root, scope: .init(library: library))
        port = ResourceSessionFaultPort(store)
        let clock = self.clock
        session = CoreResourceSession(port: port, library: library, commandBuffer: buffer, clock: { clock.now() })
    }
    func file(_ text: String, name: String = "own.txt") throws -> CoreResourceImportSource {
        let url = sources.appendingPathComponent(UUID().uuidString + "-" + name)
        try Data(text.utf8).write(to: url)
        return CoreResourceImportSource(try CoreResourceSourceReader(root: sources).open(url))
    }
    func select(_ text: String, name: String, notes: String = "") throws {
        session.creator.source = try file(text); session.creator.name = name; session.creator.notes = notes
    }
    func seed() async throws -> ResourceSnapshot {
        try select("initial own bytes", name: "Original")
        #expect(await session.saveCreator())
        return try #require(session.items.first)
    }
    func close() { try? store.close(); try? FileManager.default.removeItem(at: root) }
}

final class ResourceSessionFaultPort: ResourcePersistencePort, ResourceRecyclingPort, @unchecked Sendable {
    enum Mode { case normal, notWritten, lostReply, stageFailure }
    struct Stage: Equatable { let request: CommitRequestRef; let version: ContentVersionRef }
    private let store: TemporaryTaskStore
    private let lock = NSRecursiveLock()
    private var mode: Mode = .normal
    private var recordedRequests: [LocalResourceRequest] = []
    private var recordedStages: [Stage] = []
    private var recordedResolutions: [CommitRequestRef] = []
    private var unpublished: [Bool] = []
    private var mainThreadIO = false
    private var barrier: ResourceStageBarrier?
    private var openBarrier: ResourceStageBarrier?
    init(_ store: TemporaryTaskStore) { self.store = store }
    var next: Mode {
        get { lock.lock(); defer { lock.unlock() }; return mode }
        set { lock.lock(); defer { lock.unlock() }; mode = newValue }
    }
    var requests: [LocalResourceRequest] { lock.lock(); defer { lock.unlock() }; return recordedRequests }
    var stages: [Stage] { lock.lock(); defer { lock.unlock() }; return recordedStages }
    var resolutions: [CommitRequestRef] { lock.lock(); defer { lock.unlock() }; return recordedResolutions }
    var stageObservedUnpublished: [Bool] { lock.lock(); defer { lock.unlock() }; return unpublished }
    var performedByteIOOnMainThread: Bool { lock.lock(); defer { lock.unlock() }; return mainThreadIO }
    func blockStage(_ value: ResourceStageBarrier) { lock.lock(); barrier = value; lock.unlock() }
    func blockOpen(_ value: ResourceStageBarrier) { lock.withLock { openBarrier = value } }
    func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion { try store.stageResource(input) }
    func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion {
        lock.lock(); defer { lock.unlock() }
        mainThreadIO = mainThreadIO || Thread.isMainThread
        recordedStages.append(.init(request: input.request, version: input.version))
        barrier?.wait()
        if mode == .stageFailure { mode = .normal; throw TaskPersistenceError.unavailable }
        let result = try store.stageResource(input)
        unpublished.append(try store.readResource(input.version.object) == nil)
        return result
    }
    func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot? { try store.readResource(reference) }
    func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot { try store.readResourceTarget(lookup) }
    func listResources(limit: Int, after: ObjectID?) throws -> ResourcePage { try store.listResources(limit: limit, after: after) }
    func readRecycledResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot { try store.readRecycledResourceTarget(lookup) }
    func listRecycledResources(limit: Int, after: ObjectID?) throws -> ResourcePage { try store.listRecycledResources(limit: limit, after: after) }
    func inspectRecycledResource(_ expected: ObjectRevisionRef, version: ContentVersionRef?) throws -> ResourceRead {
        try store.inspectRecycledResource(expected, version: version)
    }
    func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead { try store.openResourceVersion(reference) }
    func openResource(_ reference: ContentReference) throws -> ResourceRead {
        let blocked = lock.withLock {
            mainThreadIO = mainThreadIO || Thread.isMainThread
            let current = openBarrier
            openBarrier = nil
            return current
        }
        blocked?.wait()
        return try store.openResource(reference)
    }
    func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        lock.lock(); recordedResolutions.append(reference); lock.unlock()
        return try store.resolveResource(reference)
    }
    func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot> {
        lock.lock(); defer { lock.unlock() }
        mainThreadIO = mainThreadIO || Thread.isMainThread
        recordedRequests.append(request)
        let selected = mode; mode = .normal
        if selected == .notWritten { throw TaskPersistenceError.unavailable }
        let outcome = try store.commitResource(request)
        return selected == .lostReply ? .indeterminate(request.reference) : outcome
    }
}

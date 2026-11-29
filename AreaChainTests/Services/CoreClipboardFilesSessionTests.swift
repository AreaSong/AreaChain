import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardFilesSessionTests {
    @Test func commandAndButtonImportIndependentResourcesThenFixedReferenceSurvivesSourceDeletionHistoryClearAndReopen() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let bytes = Data("own file /task create\n中文\n".utf8), first = try f.base.file("B-first.txt", bytes), second = try f.base.file("A-second.txt", bytes)
        try await f.observe([first, second])
        let observation = try #require(f.files.observations.first?.input.observation)
        let command = "/clipboard import-files --observation \(observation)"
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.files.work?.value
        #expect(f.base.task.session.commandBuffer.text.isEmpty)
        let row = try #require(f.files.rows.first)
        #expect(row.items.map(\.member.resource.content.filename) == ["B-first.txt", "A-second.txt"])
        #expect(row.items.allSatisfy { $0.outcome != nil })
        let a = row.items[0].member.resource, b = row.items[1].member.resource
        #expect(a.metadata.reference.object != b.metadata.reference.object && a.content.digest == b.content.digest)
        #expect(f.workspace.submit("/record create --title \"Files reference\""))
        let reference = "/content reference-add \"Files reference\" --owner record --to \"B-first.txt\" --to-owner resource"
            + " --version \(a.content.reference.contentRevision.rawValue.uuidString)"
        f.workspace.tasks.commandDraft = reference
        #expect(f.workspace.submit(reference) && f.workspace.tasks.commandDraft.isEmpty)
        try FileManager.default.removeItem(at: first); try FileManager.default.removeItem(at: second)
        #expect(f.workspace.invokeClipboard(.clear)); #expect(f.files.observations.isEmpty)
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library)); defer { try? reopened.close() }
        let saved = try reopened.readRecordTarget(.name("Files reference"))
        let relation = try #require(saved.document.blocks.compactMap { block -> RelationRef? in
            if case .reference(_, let relation) = block.content { return relation }; return nil
        }.first)
        #expect(relation.target == .fixed(a.content.reference)); #expect(try reopened.openResource(relation.target).bytes == bytes)
        let fresh = CoreClipboardFilesSession(port: reopened, library: f.base.task.library, commandBuffer: .init(), reader: f.reader)
        try fresh.reload(); await fresh.work?.value
        #expect(fresh.verified.isEmpty)
        try fresh.recover(row.input.reference, retry: true); await fresh.work?.value
        #expect(fresh.verified.count == 2 && fresh.canClose)
        #expect(try reopened.listResources(limit: 10).items.count == 2)
    }
    @Test func partialFailureNormalReopenResumesOnlyOriginalUnfinishedMemberAndKeepsLaterInput() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let first = try f.base.file("first.bin", Data([1])), second = try f.base.file("second.bin", Data([2]))
        let third = try f.base.file("third.bin", Data([3]))
        try await f.observe([first, second, third]); f.port.failPublicationAt = 2
        let observation = try #require(f.files.observations.first?.input.observation)
        let original = "/clipboard import-files --observation \(observation)"
        f.base.task.session.commandBuffer.text = original
        #expect(!f.workspace.submit(original)); f.base.task.session.commandBuffer.text = "later input"
        await f.files.work?.value
        let row = try #require(f.files.rows.first)
        #expect(row.items[0].outcome != nil && row.items[1].outcome == nil && row.items[2].outcome == nil && f.files.canClose)
        #expect(try f.base.task.store.readResource(row.items[2].member.resource.metadata.reference.object) == nil)
        #expect(f.base.task.session.commandBuffer.text == "later input")
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 1)
        try FileManager.default.removeItem(at: first); try FileManager.default.removeItem(at: second)
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library)); defer { try? reopened.close() }
        let fresh = CoreClipboardFilesSession(port: reopened, library: f.base.task.library, commandBuffer: .init(), reader: f.reader)
        try fresh.reload(); await fresh.work?.value
        try fresh.recover(row.input.reference, retry: true); await fresh.work?.value
        #expect(fresh.rows.first?.input == row.input && fresh.rows.first?.items.allSatisfy { $0.outcome != nil } == true)
        #expect(try reopened.listResources(limit: 10).items.count == 3)
        #expect(try reopened.openResource(.fixed(row.items[1].member.resource.content.reference)).bytes == Data([2]))
    }
    @Test func badPageOrderAndBeforeCursorPreserveOldRowsNextAndCommand() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let file = try f.base.file("page.txt", Data([3])); try await f.observe([file])
        let observation = try #require(f.files.observations.first)
        var rows: [FileImportBatchSnapshot] = []
        for _ in 0..<50 {
            let input = try observation.executionInput()
            rows.append(try .init(input: input, items: input.members.map { .init(member: $0, outcome: nil) }))
        }
        rows.sort { $0.input.reference.batch.uuidString < $1.input.reference.batch.uuidString }
        f.port.page = .init(items: rows, next: rows.last?.input.reference.batch)
        try f.files.reload(); await f.files.work?.value
        let old = f.files.rows, next = f.files.next
        let bad = try observation.executionInput(),
            low = FileImportBatchRef(library: f.base.task.library, batch: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!)
        let before = try FileImportBatchInput(reference: low, capturedAt: bad.capturedAt, members: bad.members, observation: bad.observation)
        let beforeRow = try FileImportBatchSnapshot(input: before, items: before.members.map { .init(member: $0, outcome: nil) })
        for page in [FileImportBatchPage(items: Array(rows.reversed()), next: rows.first?.input.reference.batch),
                     FileImportBatchPage(items: [beforeRow], next: nil), FileImportBatchPage(items: [], next: UUID())] {
            f.port.page = page; let command = "/clipboard more-file-batches"
            f.base.task.session.commandBuffer.text = command
            #expect(!f.workspace.submit(command)); await f.files.work?.value
            #expect(f.files.rows == old && f.files.next == next)
            #expect(f.base.task.session.commandBuffer.text == command)
        }
    }
}

@MainActor final class FilesSessionFixture {
    let base: CoreResourceWorkspaceFixture
    let clipboard: CoreClipboardSession
    let workspace: CoreWorkspaceSession
    let reader: CoreClipboardFilesReader
    let files: CoreClipboardFilesSession
    let port: FilesSessionPort
    let board: NSPasteboard
    init(collections: Bool = false, checkpoint: @escaping @Sendable (Int) throws -> Void = { _ in }) throws {
        base = try CoreResourceWorkspaceFixture()
        let name = "com.areachain.privacy-qa.clipboard.files." + UUID().uuidString
        board = NSPasteboard(name: .init(name))
        reader = try .init(name: name, sourceReader: .init(root: base.sourceRoot), library: base.task.library, hashCheckpoint: checkpoint)
        clipboard = try .init(port: base.task.store, library: base.task.library, commandBuffer: base.task.session.commandBuffer,
            reader: CoreClipboardObservationReader(name: name + ".images"))
        port = FilesSessionPort(base.task.store)
        files = .init(port: port, library: base.task.library, commandBuffer: base.task.session.commandBuffer, reader: reader)
        workspace = .init(tasks: base.task.session, records: base.records, objects: base.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: base.resources, clipboard: clipboard)
        if collections {
            workspace.installCollections(.init(port: base.task.store, library: base.task.library, commandBuffer: base.task.session.commandBuffer))
        }
        workspace.installClipboardFiles(files)
        workspace.navigation.selectedTab = .clipboard
    }
    func observe(_ urls: [URL]) async throws {
        let items = urls.map { url in let item = NSPasteboardItem(); item.setData(Data(url.absoluteString.utf8), forType: .fileURL); return item }
        board.clearContents(); try #require(board.writeObjects(items)); try files.observe(sample: false); await files.work?.value
        try #require(!files.observations.isEmpty)
    }
    func close() { board.releaseGlobally(); base.close() }
}
final class FilesSessionPort: FileImportBatchPort, @unchecked Sendable {
    let base: TemporaryTaskStore
    private let proofLock = NSLock()
    private var storedRestorationChecks: [[CollectionRestorationCheck]] = []
    private var storedRestorationReply = RestorationReplyMode.normal
    var restorationChecks: [[CollectionRestorationCheck]] { proofLock.withLock { storedRestorationChecks } }
    var restorationReply: RestorationReplyMode {
        get { proofLock.withLock { storedRestorationReply } }
        set { proofLock.withLock { storedRestorationReply = newValue } }
    }
    var page: FileImportBatchPage?
    var losePrepareReply = false
    var corruptPublishReceipt = false
    var failPublicationAt: Int?
    var loseCollectionReply = false
    var wrongCollectionReceipt = false
    private(set) var collectionPublications = 0
    private var publications = 0
    init(_ base: TemporaryTaskStore) { self.base = base }
    func prepareFileImportBatch(_ input: FileImportBatchInput) throws -> FileImportBatchPreparation {
        let result = try base.prepareFileImportBatch(input)
        if losePrepareReply { losePrepareReply = false; throw CoreClipboardFailure.unavailable }; return result
    }
    func readFileImportBatch(_ ref: FileImportBatchRef) throws -> FileImportBatchSnapshot? { try base.readFileImportBatch(ref) }
    func verifyCollectionRestorations(_ checks: [CollectionRestorationCheck]) throws -> [CollectionRestorationVerification] {
        proofLock.withLock { storedRestorationChecks.append(checks) }
        return try restorationReply.transform(base.verifyCollectionRestorations(checks))
    }
    func listFileImportBatches(limit: Int, after: UUID?) throws -> FileImportBatchPage { try page ?? base.listFileImportBatches(limit: limit, after: after) }
    func prepareFileImportMember(_ ref: FileImportBatchRef, member: UUID, source: (any ResourceByteSource)?) throws -> FileImportMemberPreparation {
        try base.prepareFileImportMember(ref, member: member, source: source)
    }
    func publishFileImportMember(_ ref: FileImportBatchRef, member: UUID) throws -> CommitOutcome<ResourceSnapshot> {
        publications += 1
        if publications == failPublicationAt { throw CoreClipboardFailure.unavailable }
        let result = try base.publishFileImportMember(ref, member: member)
        if corruptPublishReceipt, case .committed(let receipt) = result {
            let old = receipt.output.content
            let wrong = try ResourceContentVersion(reference: old.reference, filename: old.filename, mediaType: old.mediaType,
                byteCount: old.byteCount, digest: String(repeating: "0", count: 64))
            return try .committed(.init(request: receipt.request, commit: receipt.commit,
                output: .init(metadata: receipt.output.metadata, content: wrong)))
        }
        return result
    }
    func resolveFileImportMember(_ ref: FileImportBatchRef, member: UUID) throws -> CommitOutcome<ResourceSnapshot>? {
        try base.resolveFileImportMember(ref, member: member)
    }
    func publishFileImportCollection(_ ref: FileImportBatchRef) throws -> CommitOutcome<ManualCollectionSnapshot> {
        collectionPublications += 1
        let result = try base.publishFileImportCollection(ref)
        if case .committed(let receipt) = result {
            if loseCollectionReply { loseCollectionReply = false; return .indeterminate(receipt.request) }
            if wrongCollectionReceipt {
                return .committed(.init(request: receipt.request, commit: .init(rawValue: UUID()), output: receipt.output))
            }
        }
        return result
    }
}

extension CoreClipboardFilesSessionTests {
    @Test func lostPrepareReplyKeepsOriginalIntentUntilRecoveryAndNeverReobservesTheBoard() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let file = try f.base.file("frozen.txt", Data([4])); try await f.observe([file]); f.port.losePrepareReply = true
        let observation = try #require(f.files.observations.first?.input.observation)
        let original = "/clipboard import-files --observation \(observation)"
        f.base.task.session.commandBuffer.text = original
        #expect(!f.workspace.submit(original)); await f.files.work?.value
        let input = try #require(f.files.pending.values.first)
        #expect(!f.files.canClose && f.files.rows.isEmpty && f.files.verified.isEmpty)
        #expect(throws: CoreClipboardFailure.busy) { try f.clipboard.clearHistory() }
        f.board.clearContents(); f.base.task.session.commandBuffer.text = "later user text"
        try f.files.recover(input.reference, retry: true); await f.files.work?.value
        #expect(f.files.rows.first?.input == input && f.files.canClose && f.files.pending.isEmpty)
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 1)
        #expect(f.base.task.session.commandBuffer.text == "later user text")
    }
    @Test func previouslyVerifiedBatchCannotReappearWithAnotherVersionAfterLeavingThePage() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let file = try f.base.file("trusted.txt", Data([5])); try await f.observe([file])
        let observation = try #require(f.files.observations.first?.input.observation)
        try f.files.retain(observation); await f.files.work?.value
        let original = try #require(f.files.rows.first), member = original.input.members[0], old = member.resource.content
        #expect(try f.files.published(original.input.reference, member: member.id) == old.reference)
        f.port.page = .init(items: [], next: nil); try f.files.reload(); await f.files.work?.value
        #expect(f.files.rows.isEmpty)
        let changed = try ResourceContentVersion(reference: .init(object: old.reference.object, contentRevision: .fresh()),
            filename: old.filename, mediaType: old.mediaType, byteCount: old.byteCount, digest: old.digest)
        let resource = try ResourceSnapshot(metadata: member.resource.metadata, content: changed)
        let fakeMember = try FileImportMember(id: member.id, source: member.source,
            request: .init(reference: member.request.reference, mutation: .create(resource)))
        let fakeInput = try FileImportBatchInput(reference: original.input.reference, capturedAt: original.input.capturedAt,
            members: [fakeMember], observation: original.input.observation)
        let fake = try FileImportBatchSnapshot(input: fakeInput, items: [.init(member: fakeMember,
            outcome: .alreadyCommitted(.init(request: member.request.reference, commit: .init(rawValue: UUID()), output: resource)))])
        f.port.page = .init(items: [fake], next: nil)
        let command = "/clipboard file-batches"; f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.files.work?.value
        #expect(f.files.rows.isEmpty && f.files.next == nil && f.base.task.session.commandBuffer.text == command)
        #expect(throws: CoreClipboardFailure.invalidTarget) { try f.files.published(original.input.reference, member: member.id) }
        f.port.page = nil; try f.files.reload(); await f.files.work?.value
        #expect(!f.files.verified.contains(member.request.reference))
        try f.files.recover(original.input.reference, retry: false); await f.files.work?.value
        #expect(try f.files.published(original.input.reference, member: member.id) == old.reference)
    }
    @Test func sameReferenceWrongFullReceiptDoesNotVerifyOrAcknowledgeAndOriginalResolveRecovers() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let file = try f.base.file("receipt.txt", Data([6])); try await f.observe([file]); f.port.corruptPublishReceipt = true
        let observation = try #require(f.files.observations.first?.input.observation)
        let command = "/clipboard import-files --observation \(observation)"; f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.files.work?.value
        let row = try #require(f.files.rows.first)
        #expect(f.files.verified.isEmpty && row.items[0].outcome == nil && f.files.canClose)
        #expect(f.base.task.session.commandBuffer.text == command)
        #expect(throws: CoreClipboardFailure.invalidTarget) { try f.files.published(row.input.reference, member: row.input.members[0].id) }
        try f.files.recover(row.input.reference, retry: true); await f.files.work?.value
        #expect(f.files.pending.isEmpty && f.base.task.session.commandBuffer.text.isEmpty)
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 1)
    }
}

extension CoreClipboardFilesSessionTests {
    @Test func explicitCancelDuringInitialHashPublishesNothingAndAllowsClose() async throws {
        let barrier = FilesObservationBarrier(); defer { barrier.release() }
        let f = try FilesSessionFixture(checkpoint: { _ in try barrier.checkpoint() }); defer { f.close() }
        let file = try f.base.file("cancel.txt", Data(repeating: 1, count: 2048)), item = NSPasteboardItem()
        item.setData(Data(file.absoluteString.utf8), forType: .fileURL)
        f.board.clearContents(); try #require(f.board.writeObjects([item]))
        try f.files.observe(sample: false)
        for _ in 0..<1000 { if barrier.entered { break }; try await Task.sleep(for: .milliseconds(2)) }
        try #require(barrier.entered); #expect(f.files.canCancelObservation && !f.files.canClose)
        let command = "/clipboard cancel-files"; f.base.task.session.commandBuffer.text = command
        #expect(f.workspace.submit(command)); barrier.release(); await f.files.work?.value
        #expect(f.files.canClose && !f.files.canCancelObservation && f.files.observations.isEmpty && f.files.rows.isEmpty)
        #expect(f.files.messageKey == "clipboard.files.cancelled" && f.base.task.session.commandBuffer.text.isEmpty)
        #expect(try f.base.task.store.listResources(limit: 10).items.isEmpty)
        #expect(try f.base.task.store.listFileImportBatches(limit: 10).items.isEmpty)
    }
}
final class FilesObservationBarrier: @unchecked Sendable {
    private let lock = NSLock(), signal = DispatchSemaphore(value: 0)
    private var didEnter = false
    private var shouldBlock: Bool
    init(blocked: Bool = true) { shouldBlock = blocked }
    func arm() { lock.withLock { shouldBlock = true } }
    var entered: Bool { lock.withLock { didEnter } }
    func checkpoint() throws {
        guard lock.withLock({ if !shouldBlock { return false }; didEnter = true; return true }) else { return }
        _ = signal.wait(timeout: .now() + 10); try Task.checkCancellation()
    }
    func release() { signal.signal() }
}

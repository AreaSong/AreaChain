import ApplicationCore
import CoreContracts
import CoreGraphics
import ImageIO
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreBookmarkOfflineTests {
    @Test func QAAssemblyRespondsOnlyToItsRegisteredSyntheticAddresses() async throws {
        let client = try #require(CoreBookmarkOfflineFixture.client())
        let deadline = ContinuousClock().now.advanced(by: .seconds(5))
        let page = try await client.fetch(CoreBookmarkOfflineFixture.address, limit: 4_096, deadline: deadline)
        #expect(!page.bytes.isEmpty)
        await #expect(throws: CoreBookmarkFetchError.self) {
            try await client.fetch("https://reading-fixture.areachain.example/unregistered", limit: 4_096, deadline: deadline)
        }
    }

    @Test func fixedImageAndArticleSurviveColdReopenAndLaterVersionsWithoutTransport() async throws {
        let f = try BookmarkOfflineFixture()
        defer { try? f.store.close() }
        try f.create()
        let original = try #require(f.workspace.bookmarks?.activeDraft?.baseline)
        try await f.fetch()
        let archive = try f.archive()
        let first = try #require(archive.versions.first)
        #expect(first.isPartial && first.originalURL == BookmarkOfflineFixture.url && first.finalURL.hasSuffix("#saved"))
        #expect(first.images.count == 2 && first.images.last?.outcome == .omitted(.deniedAddress))
        let image = try #require(first.document.relations.first)
        try #require(f.command("/bookmark snapshot-open Archive"))
        let firstReader = try #require(archive.reader)
        #expect(firstReader.snapshot.version == first.version)
        if case .fixed(let version) = image.target {
            guard case .image = try await archive.image(version) else { throw BookmarkOfflineError.unavailableImage }
        } else { Issue.record("Expected fixed image") }

        try await f.fetch()
        #expect(archive.versions.count == 2 && archive.versions.last == first && archive.reader?.snapshot.version == first.version)
        let storedBookmark = try f.store.readBookmark(original.reference.object)
        #expect(storedBookmark == original)
        try f.store.close()

        let reopened = try f.disk.slot.openExisting()
        defer { try? reopened.store.close() }
        let fresh = try CoreWorkspaceAssembly(port: reopened.store, library: reopened.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        #expect(fresh.registry.action(for: .init("bookmark.fetch")) == nil)
        fresh.tasks.commandDraft = "/bookmark snapshot-resolve --target Archive --version \(first.version.contentRevision.rawValue)"
        #expect(!fresh.tasks.submitCommand())
        await fresh.bookmarks?.archive?.work?.value
        #expect(fresh.bookmarks?.archive?.messageKey == "bookmarks.offline.verified")
        let read = fresh.open(.fixed(first.version), position: .object)
        #expect(read && fresh.bookmarks?.archive?.reader?.snapshot == first)
        let exact = try reopened.store.openResource(image.target)
        #expect(exact.bytes == f.png)
        fresh.tasks.commandDraft = "/search query TableNeedle"
        _ = fresh.tasks.submitCommand()
        await fresh.search?.pendingOperation?.value
        let hit = try #require(fresh.search?.items.first)
        #expect(hit.kind == .bookmark && hit.locations.count == 1 && hit.documentVersion != first.version)
        fresh.tasks.commandDraft = #"/search query "First verifiable text""#
        try #require(fresh.tasks.submitCommand())
        await fresh.search?.pendingOperation?.value
        #expect(fresh.search?.query?.text == "First verifiable text" && fresh.search?.items.isEmpty == true)
    }

    @Test func lostPublishReceiptIsRecoveredByOriginalReferenceWithoutRepeatingTransport() async throws {
        let f = try BookmarkOfflineFixture()
        defer { try? f.store.close() }
        try f.create()
        try #require(f.command("/bookmark create --url https://archive.example.test/other --title Other"))
        let gate = OfflinePreparationGate()
        defer { gate.release() }
        let port = OfflineFaultPort(f.store, published: { try gate.pause() })
        let replacement = CoreBookmarkArchiveSession(port: port, resources: f.store, client: f.client,
            buffer: f.workspace.tasks.commandBuffer)
        f.workspace.bookmarks?.archive = replacement
        #expect(!f.command("/bookmark fetch Archive"))
        for _ in 0..<300 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        try #require(gate.entered)
        try #require(f.command("/bookmark snapshot-list Other"))
        gate.release()
        await replacement.work?.value
        #expect(replacement.messageKey == "bookmarks.offline.uncertain" && replacement.pending.isEmpty)
        #expect(!f.workspace.checkCanClose())
        try #require(f.command("/bookmark snapshot-list Archive"))
        let ref = try #require(replacement.pending.first)
        let recorded = try f.store.readBookmarkOfflineJournal(ref)
        guard case .published = recorded else { throw BookmarkOfflineError.invalidRequest }
        let before = await f.transfers.requests
        let retry = "/bookmark snapshot-retry --invocation \(ref.invocation.rawValue) --request \(ref.request.rawValue)"
        port.hideNextJournalRead()
        #expect(!f.command(retry))
        await replacement.work?.value
        #expect(replacement.hasUnconfirmed && !replacement.pending.isEmpty && f.workspace.tasks.commandDraft == retry)
        #expect(!f.command(retry))
        await replacement.work?.value
        #expect(replacement.messageKey == "bookmarks.offline.verified" && replacement.pending.isEmpty)
        let after = await f.transfers.requests
        #expect(before == after)
    }

    @Test func stoppingUsesTheOriginalRequestAndDoesNotStopAnotherCapture() async throws {
        let f = try BookmarkOfflineFixture()
        defer { try? f.store.close() }
        try f.create()
        let archive = try f.archive()
        await f.transfers.pauseNext()
        #expect(!f.command("/bookmark fetch Archive"))
        let first = try #require(archive.stoppable)
        try await f.awaitRequests(1)
        try #require(f.command(f.stopCommand(first)))
        await archive.work?.value
        #expect(archive.messageKey == "bookmarks.offline.stopped")
        let journal = try f.store.readBookmarkOfflineJournal(first)
        guard case .awaitingContent(let original) = journal else { throw BookmarkOfflineError.missingPreparation }
        #expect(original.request == first && archive.versions.isEmpty)

        await f.transfers.pauseNext()
        #expect(!f.command("/bookmark fetch Archive"))
        let second = try #require(archive.stoppable)
        try await f.awaitRequests(2)
        #expect(second != first && !f.command(f.stopCommand(first)) && archive.stoppable == second)
        try #require(f.command(f.stopCommand(second)))
        await archive.work?.value
        #expect(archive.versions.isEmpty && archive.pending.contains(first) && archive.pending.contains(second))
    }

    @Test func stopAfterDurablePreparationPreservesTheManifestForTheOriginalRetry() async throws {
        let f = try BookmarkOfflineFixture(), gate = OfflinePreparationGate()
        defer { gate.release(); try? f.store.close() }
        try f.create()
        let port = OfflineFaultPort(f.store, loseReply: false, prepared: { try gate.pause() })
        let archive = CoreBookmarkArchiveSession(port: port, resources: f.store, client: f.client,
            buffer: f.workspace.tasks.commandBuffer)
        f.workspace.bookmarks?.archive = archive
        #expect(!f.command("/bookmark fetch Archive"))
        let ref = try #require(archive.stoppable)
        for _ in 0..<300 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        try #require(gate.entered)
        try #require(f.command(f.stopCommand(ref)))
        gate.release()
        await archive.work?.value
        let journal = try f.store.readBookmarkOfflineJournal(ref)
        guard case .prepared(let prepared) = journal else { throw BookmarkOfflineError.missingPreparation }
        let prior = await f.transfers.requests
        #expect(archive.versions.isEmpty && prepared.assets.count == 1)
        #expect(!f.command("/bookmark snapshot-retry --invocation \(ref.invocation.rawValue) --request \(ref.request.rawValue)"))
        await archive.work?.value
        let after = await f.transfers.requests
        #expect(archive.versions == [prepared.snapshot] && after == prior)
    }

    @Test func highlyCompressedRasterCannotExceedDecodedPixelBudgetAndStageMustMatchIncomingBytes() async throws {
        let f = try BookmarkOfflineFixture()
        defer { try? f.store.close() }
        try f.create()
        let source = try #require(f.workspace.bookmarks?.activeDraft?.baseline)
        let image = try largePNG()
        #expect(image.count < CoreBookmarkOfflineBudget.image)
        let transport = OfflineFixtureTransport(png: image)
        let intent = try BookmarkOfflineIntent(request: .init(library: f.workspace.library, invocation: .fresh(), request: .fresh()),
            source: source, version: .init(object: source.reference.object, contentRevision: .fresh()))
        let story = CoreBookmarkArchiveBuilder(client: transport.client(), stageResource: { _ in
            Issue.record("Oversized decoded image reached staging")
            throw BookmarkOfflineError.unavailableImage
        }, clock: { .now })
        let partial = try await story.prepare(intent, deadline: ContinuousClock().now.advanced(by: .seconds(10)))
        #expect(partial.snapshot.images.first?.outcome == .omitted(.tooLarge) && partial.assets.isEmpty)

        let corruptStage = CoreBookmarkArchiveBuilder(client: f.client, stageResource: { input in
            try .init(reference: input.version, filename: input.filename, mediaType: input.mediaType, byteCount: input.data.count,
                digest: String(repeating: "0", count: 64))
        }, clock: { .now })
        await #expect(throws: BookmarkOfflineError.unavailableImage) {
            try await corruptStage.prepare(intent, deadline: ContinuousClock().now.advanced(by: .seconds(10)))
        }
    }

    private func largePNG() throws -> Data {
        let width = 4096
        let context = try #require(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func scriptOnlyResponseDoesNotPublishAnEmptyVersion() throws {
        let source = try #require(URL(string: BookmarkOfflineFixture.url))
        let page = CoreBookmarkFetched(finalURL: source, mediaType: "text/html",
            bytes: Data("<html><body><script>document.write('secret')</script></body></html>".utf8), transferredBytes: 66)
        #expect(throws: BookmarkOfflineError.noReadableBody) { try CoreBookmarkHTML.read(page) }
    }
}

@MainActor final class BookmarkOfflineFixture {
    static let url = "https://archive.example.test/article"
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let workspace: CoreWorkspaceSession
    let client: CoreBookmarkHTTP
    let transfers: OfflineFixtureTransport
    let png: Data

    init() throws {
        disk = try .init()
        let opened = try disk.slot.createAndOpen()
        store = opened.store
        png = try #require(Data(base64Encoded: """
            iVBORw0KGgoAAAANSUhEUgAAAGAAAABACAYAAADlNHIOAAAAsklEQVR4nO3RsRGAMAwEQVdB
            ozRJRBFUQAemBgKNfuwNPpdux/28s3LHeUUt7d+RdhAAAAAAAAAAAAAAAAAAAAAAAICgZQMA
            AEDUQQAAAAAAAAAAAAAAAACwPEB3wNWCAgAAAAAAAAAAAAAAAAAAAAAA7AywW9C/9wMAACDq
            IAAAAAAAAAAAAAAAAAAAIGjpAAAAEHVQd3AAAdEBBA0AAAAAAAAAAABACYCgvQMAAACAxn0o
            vIUN0ZBt9gAAAABJRU5ErkJggg==
            """, options: .ignoreUnknownCharacters))
        transfers = OfflineFixtureTransport(png: png)
        client = transfers.client()
        let assembly = try CoreWorkspaceAssembly(port: store, library: opened.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        let resources = CoreResourceSession(port: store, library: opened.library, commandBuffer: assembly.tasks.commandBuffer)
        workspace = assembly.makeWorkspace(companions: .init(resources: resources, bookmarkFetch: client))
    }

    func command(_ text: String) -> Bool { workspace.tasks.commandDraft = text; return workspace.tasks.submitCommand() }

    func create() throws {
        try #require(command("/bookmark create --url \(Self.url) --title Archive --notes Original"))
        try #require(command("/bookmark open Archive"))
    }

    func archive() throws -> CoreBookmarkArchiveSession { try #require(workspace.bookmarks?.archive) }

    func stopCommand(_ ref: CommitRequestRef) -> String {
        "/bookmark snapshot-stop --invocation \(ref.invocation.rawValue) --request \(ref.request.rawValue)"
    }

    func awaitRequests(_ count: Int) async throws {
        for _ in 0..<300 {
            if await transfers.requests.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CoreBookmarkFetchError.timedOut
    }

    func fetch() async throws {
        let session = try archive()
        #expect(!command("/bookmark fetch Archive"))
        await session.work?.value
        #expect(session.messageKey == "bookmarks.offline.partial")
    }
}

actor OfflineFixtureTransport {
    private let png: Data
    private(set) var requests: [String] = []
    private var captures = 0
    private var pauses = false

    func pauseNext() { pauses = true }

    init(png: Data) { self.png = png }

    nonisolated func client() -> CoreBookmarkHTTP {
        .init(resolve: { host, _ in
            guard host == "archive.example.test", let address = CoreBookmarkAddress("93.184.216.34") else {
                throw CoreBookmarkFetchError.unregisteredFixture
            }
            return [address]
        }, localAddresses: { [] }, exchange: { [self] hop, _, _ in try await self.respond(hop) })
    }

    private func respond(_ hop: CoreBookmarkApprovedHop) async throws -> CoreBookmarkResponse {
        let address = hop.url.wireURL.absoluteString
        requests.append(address)
        if pauses {
            pauses = false
            try await Task.sleep(for: .seconds(20))
        }
        switch address {
        case "https://archive.example.test/article":
            captures += 1
            return .init(status: 302, headers: ["location": ["/page#saved"]], bytes: Data())
        case "https://archive.example.test/page":
            let head = captures == 1 ? "<p>First verifiable text</p>" : "<table><tr><td>TableNeedle</td></tr></table>"
            let html = "<article>\(head)<img src='/pic.png'><img src='http://127.0.0.1/local.png'></article>"
            return .init(status: 200, headers: ["content-type": ["text/html; charset=utf-8"]], bytes: Data(html.utf8))
        case "https://archive.example.test/pic.png":
            return .init(status: 200, headers: ["content-type": ["image/png"]], bytes: png)
        default: throw CoreBookmarkFetchError.unregisteredFixture
        }
    }
}

final class OfflineFaultPort: BookmarkOfflinePersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var hiddenRead = false
    private let loseReply: Bool
    private let prepared: (@Sendable () throws -> Void)?
    private let published: (@Sendable () throws -> Void)?

    init(_ store: TemporaryTaskStore, loseReply: Bool = true, prepared: (@Sendable () throws -> Void)? = nil,
         published: (@Sendable () throws -> Void)? = nil) {
        self.store = store
        self.loseReply = loseReply
        self.prepared = prepared
        self.published = published
    }
    func beginBookmarkOffline(_ intent: BookmarkOfflineIntent) throws -> BookmarkOfflineJournal { try store.beginBookmarkOffline(intent) }
    func prepareBookmarkOffline(_ preparation: BookmarkOfflinePreparation) throws -> BookmarkOfflineJournal {
        let journal = try store.prepareBookmarkOffline(preparation)
        try prepared?()
        return journal
    }
    func publishBookmarkOffline(_ request: CommitRequestRef) throws -> CommitOutcome<BookmarkOfflineSnapshot> {
        let result = try store.publishBookmarkOffline(request)
        if case .committed = result {
            try published?()
            if loseReply { return .indeterminate(request) }
        }
        return result
    }
    func hideNextJournalRead() { lock.withLock { hiddenRead = true } }

    func readBookmarkOfflineJournal(_ request: CommitRequestRef) throws -> BookmarkOfflineJournal? {
        let hide = lock.withLock {
            let hidden = hiddenRead
            hiddenRead = false
            return hidden
        }
        return hide ? nil : try store.readBookmarkOfflineJournal(request)
    }
    func bookmarkOfflineRequests(for bookmark: ObjectRef) throws -> [CommitRequestRef] { try store.bookmarkOfflineRequests(for: bookmark) }
    func readBookmarkOffline(_ version: ContentVersionRef) throws -> BookmarkOfflineSnapshot? { try store.readBookmarkOffline(version) }
    func requestForBookmarkOfflineVersion(_ version: ContentVersionRef) throws -> CommitRequestRef? {
        try store.requestForBookmarkOfflineVersion(version)
    }
    func listBookmarkOffline(_ bookmark: ObjectRef, limit: Int, after: ContentRevision?) throws -> BookmarkOfflinePage {
        try store.listBookmarkOffline(bookmark, limit: limit, after: after)
    }
}

final class OfflinePreparationGate: @unchecked Sendable {
    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var didEnter = false

    var entered: Bool { lock.withLock { didEnter } }

    func pause() throws {
        lock.withLock { didEnter = true }
        if signal.wait(timeout: .now() + .seconds(10)) != .success { throw CoreBookmarkFetchError.timedOut }
    }

    func release() { signal.signal() }
}

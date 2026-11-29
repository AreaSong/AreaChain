import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryWorkspaceBookmarkOfflineTests {
    @Test func sameLibraryFixturePartialBodySearchAndFixedImageSurviveTogetherWithoutFetchCapability() async throws {
        let f = try OrdinaryBookmarkWorkspaceFixture()
        let host = try f.candidate(source: .init())
        let workspace = try await f.open(host, create: true)
        try f.create(in: workspace)
        let archive = try f.archive(workspace)
        let earlier = try await f.capture(in: workspace)
        let current = try await f.capture(in: workspace)
        #expect(current.version != earlier.version && archive.versions == [current, earlier])
        let image = try f.image(in: current)
        #expect(current.images.count == 2 && current.images.last?.outcome == .omitted(.unavailable) && current.isPartial)
        try await f.verifySearch(current, in: workspace)
        let reader = try #require(archive.reader)
        let origin = try archive.originalRequest(current.version)
        let original = try #require(workspace.bookmarks?.activeDraft?.baseline)
        _ = workspace.openBookmarkReaderContent(.fixed(image), position: .object, archive: archive, readerID: reader.id)
        try #require(workspace.resourcePreviewWork != nil)
        await workspace.resourcePreviewWork?.value
        #expect(workspace.resourcePreview?.read?.content.reference == image)
        workspace.dismissPreview()
        try #require(f.command(#"/bookmark edit Fixture --notes "Later notes""#, in: workspace))
        let heldAction = try #require(workspace.registry.action(for: "bookmark.fetch") as? CoreBookmarkArchiveAction)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))

        let second = try f.candidate(source: nil)
        let readOnly = try await f.open(second, create: false)
        let saved = try f.archive(readOnly)
        #expect(workspace.library == readOnly.library && !saved.canFetch && readOnly.registry.action(for: "bookmark.fetch") == nil)
        let laterInput = "Retain latest input"
        second.session.commandBuffer.text = laterInput
        #expect(!heldAction.invoke(.init(bookmark: original)).success)
        #expect(!workspace.openBookmarkReaderContent(.fixed(image), position: .object, archive: archive, readerID: reader.id))
        await #expect(throws: BookmarkOfflineError.invalidRequest) { try await archive.image(image, readerID: reader.id) }
        #expect(second.session.commandBuffer.text == laterInput)
        try await f.verifySearch(current, in: readOnly)
        let oldReaderID = try #require(saved.reader?.id)
        let closeReader = try #require(readOnly.registry.action(for: "bookmark.snapshot-close") as? CoreBookmarkArchiveAction)
        try #require(f.command("/bookmark snapshot-open Fixture --version \(earlier.version.contentRevision.rawValue)", in: readOnly))
        #expect(!closeReader.invoke(.init(readerID: oldReaderID)).success && saved.reader?.snapshot == earlier)
        #expect(!f.command(f.recovery(.resolve, origin), in: readOnly))
        await saved.work?.value
        #expect(saved.messageKey == "bookmarks.offline.verified" && saved.reader?.snapshot == earlier)
        #expect(try saved.originalRequest(current.version) == origin)
        let metadata = try readOnly.bookmarks?.current(current.version.object)
        #expect(metadata?.notes == "Later notes")
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: second.session))
    }

    @Test func unregisteredFixtureNeverPublishesAndAwaitingRequestCannotBeReplayedAsCaptured() async throws {
        let f = try OrdinaryBookmarkWorkspaceFixture(), host = try f.candidate(source: .init())
        let workspace = try await f.open(host, create: true)
        let wrong = CoreBookmarkOfflineFixture.address + "-unregistered"
        try f.create(address: wrong, in: workspace)
        let archive = try f.archive(workspace)
        let command = "/bookmark fetch Fixture"
        #expect(!f.command(command, in: workspace))
        let ref = try #require(archive.stoppable)
        await archive.work?.value
        #expect(archive.messageKey == "bookmarks.offline.unavailable")
        #expect(archive.versions.isEmpty && archive.pending == [ref] && !archive.hasUnconfirmed)
        #expect(workspace.resources?.items.isEmpty == true && host.session.commandBuffer.text == command)
        let retry = f.recovery(.retry, ref)
        #expect(!f.command(retry, in: workspace))
        await archive.work?.value
        #expect(archive.messageKey == "bookmarks.offline.notPrepared" && host.session.commandBuffer.text == retry)
        #expect(archive.pending == [ref] && archive.versions.isEmpty && workspace.resources?.items.isEmpty == true)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func originalPrepareAndPublishLostRepliesProtectCloseAndResolveWithoutNewVersion() async throws {
        let f = try OrdinaryBookmarkWorkspaceFixture(), gate = OfflinePreparationGate()
        defer { gate.release() }
        let host = try f.candidate(source: .init(observeArchiveWrite: { stage in
            if stage == .publication { try gate.pause() }
            throw TaskPersistenceError.unavailable
        }))
        let workspace = try await f.open(host, create: true)
        try f.create(in: workspace)
        let archive = try f.archive(workspace)
        let fetch = "/bookmark fetch Fixture"
        #expect(!f.command(fetch, in: workspace))
        let ref = try #require(archive.stoppable)
        await archive.work?.value
        #expect(archive.hasUnconfirmed && archive.pending == [ref] && archive.versions.isEmpty)
        #expect(archive.messageKey == "bookmarks.offline.uncertain" && host.session.commandBuffer.text == fetch)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
        #expect(!f.command(f.recovery(.retry, ref), in: workspace))
        try await f.wait(gate)
        let later = "Keep the later input"
        host.session.commandBuffer.text = later
        gate.release()
        await archive.work?.value
        #expect(archive.hasUnconfirmed && host.session.commandBuffer.text == later)
        #expect(!workspace.checkCanClose())
        let published = try #require(archive.versions.first)
        #expect(!f.command(f.recovery(.resolve, ref), in: workspace))
        await archive.work?.value
        #expect(!archive.hasUnconfirmed && archive.versions == [published] && archive.messageKey == "bookmarks.offline.verified")
        #expect(try archive.originalRequest(published.version) == ref)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func stopAfterDurablePreparationCanCloseAndExplicitRetryWithoutAFetchClient() async throws {
        let f = try OrdinaryBookmarkWorkspaceFixture(), gate = OfflinePreparationGate()
        defer { gate.release() }
        let first = try f.candidate(source: .init(observeArchiveWrite: { stage in
            if stage == .preparation { try gate.pause() }
        }))
        let workspace = try await f.open(first, create: true)
        try f.create(in: workspace)
        let archive = try f.archive(workspace)
        #expect(!f.command("/bookmark fetch Fixture", in: workspace))
        let ref = try #require(archive.stoppable)
        try await f.wait(gate)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: first.session))
        try #require(f.command(f.recovery(.stop, ref), in: workspace))
        gate.release()
        await archive.work?.value
        #expect(archive.messageKey == "bookmarks.offline.stopped" && archive.pending == [ref] && archive.versions.isEmpty)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: first.session))
        let second = try f.candidate(source: nil)
        let reopened = try await f.open(second, create: false)
        let loaded = try f.archive(reopened)
        #expect(!loaded.canFetch && loaded.work == nil && loaded.versions.isEmpty)
        #expect(!f.command(f.recovery(.retry, ref), in: reopened))
        await loaded.work?.value
        try #require(f.command("/bookmark snapshot-list Fixture", in: reopened))
        let published = try #require(loaded.versions.first)
        #expect(published.isPartial && loaded.versions.count == 1)
        #expect(try loaded.originalRequest(published.version) == ref)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: second.session))
    }
}

@MainActor final class OrdinaryBookmarkWorkspaceFixture {
    let disk: OrdinaryLibraryWorkspaceFixture

    init() throws { disk = try .init() }

    func candidate(
        source: OrdinaryBookmarkSource?, preferences: AppPreferences? = nil, registry: WindowRegistry? = nil, delegate: AppDelegate? = nil
    ) throws -> OrdinaryLibraryWorkspaceHost {
        let prefs: AppPreferences
        if let preferences { prefs = preferences }
        else {
            let defaults = try #require(UserDefaults(suiteName: "AreaChain.OrdinaryOffline." + UUID().uuidString))
            prefs = AppPreferences(defaults: defaults)
        }
        let delegate = delegate ?? AppDelegate()
        return try delegate.installOrdinaryWorkspaceCandidate(slot: disk.slot, preferences: prefs,
            registry: registry ?? WindowRegistry(activationPolicyHandler: { _ in }), bookmarkSource: source)
    }

    func open(_ host: OrdinaryLibraryWorkspaceHost, create: Bool) async throws -> CoreWorkspaceSession {
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(create ? "/library create" : "/library open", in: host.session))
        await host.session.work?.value
        return try #require(host.session.workspace)
    }

    func archive(_ workspace: CoreWorkspaceSession) throws -> CoreBookmarkArchiveSession {
        try #require(workspace.bookmarks?.archive)
    }

    @discardableResult func command(_ value: String, in workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = value
        return workspace.submit(value)
    }

    func create(address: String = CoreBookmarkOfflineFixture.address, in workspace: CoreWorkspaceSession) throws {
        try #require(command("/bookmark create --url \(address) --title Fixture", in: workspace))
        try #require(command("/bookmark open Fixture", in: workspace))
    }

    func capture(in workspace: CoreWorkspaceSession) async throws -> BookmarkOfflineSnapshot {
        let session = try archive(workspace)
        #expect(!command("/bookmark fetch Fixture", in: workspace))
        await session.work?.value
        #expect(session.messageKey == "bookmarks.offline.partial")
        return try #require(session.versions.first)
    }

    func image(in version: BookmarkOfflineSnapshot) throws -> ContentVersionRef {
        let relation = try #require(version.document.relations.first)
        guard case .fixed(let value) = relation.target else { throw BookmarkOfflineError.unavailableImage }
        return value
    }

    func verifySearch(_ current: BookmarkOfflineSnapshot, in workspace: CoreWorkspaceSession) async throws {
        let search = try #require(workspace.search)
        try #require(command(#"/search query "A saved paragraph""#, in: workspace))
        await search.pendingOperation?.value
        let hit = try #require(search.items.first { $0.object.object == current.version.object })
        #expect(hit.documentVersion == current.version && hit.kind == .bookmark)
        let location = try #require(hit.locations.first)
        guard case .body(let body) = location, body.owner == current.version.object else { throw BookmarkOfflineError.invalidSnapshot }
        try #require(workspace.invokeSearch(.open, input: .init(object: hit.object.object, location: location, source: search.source)))
        await search.pendingOperation?.value
        let session = try archive(workspace)
        #expect(session.reader?.snapshot == current && session.reader?.editor.location == body.position)
    }

    func recovery(_ action: CoreBookmarkArchiveOperation, _ ref: CommitRequestRef) -> String {
        "/bookmark \(action.rawValue) --request \(ref.request.rawValue) --invocation \(ref.invocation.rawValue)"
    }

    func wait(_ gate: OfflinePreparationGate) async throws {
        for _ in 0..<300 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        try #require(gate.entered)
    }
}

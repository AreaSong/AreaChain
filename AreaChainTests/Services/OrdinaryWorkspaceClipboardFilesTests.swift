import AppKit
import ApplicationCore
import CoreContracts
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryWorkspaceClipboardFilesTests {
    @Test func preparedFilesRecoverWithoutTheSourceAndPublishTheOriginalCollectionOnce() async throws {
        let f = try OrdinaryClipboardFilesFixture()
        defer { f.close() }
        var effects: [CoreClipboardFilePublicationStage] = []
        f.source.observePublication = { stage in
            effects.append(stage)
            if effects.count == 2 { throw OrdinaryFilePublicationProbe.failed }
        }
        let session = f.session(), first = try await f.open(session, create: true)
        let files = try #require(first.clipboard?.files)
        let urls = try f.seedPair()
        let observation = try await f.observe(first)
        let source = "/clipboard import-and-collect --observation \(observation) --title \"Saved files\" --mode fixed"
        #expect(!first.submit(source))
        await files.work?.value
        let partial = try #require(files.rows.first)
        let collection = try #require(partial.input.collectionRequest)
        #expect(partial.items.map { $0.outcome != nil } == [true, false] && partial.collection == nil)
        #expect(first.resources?.items.count == 1 && files.canClose)
        #expect(first.collections?.items.isEmpty == true)
        for url in urls { try FileManager.default.removeItem(at: url) }
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))

        let withoutSource = f.session(withSource: false), fresh = try await f.open(withoutSource, create: false)
        let resumed = try #require(fresh.clipboard?.files)
        #expect(fresh.library == first.library && resumed.observations.isEmpty && !resumed.hasSource)
        #expect(!fresh.submit("/clipboard file-batches")); await resumed.work?.value
        #expect(resumed.rows.first?.input == partial.input)
        let retry = "/clipboard file-retry --batch \(partial.input.reference.batch)"
        fresh.tasks.commandDraft = retry
        #expect(!fresh.submit(retry))
        fresh.tasks.commandDraft = "Keep later input"
        await resumed.work?.value
        let saved = try #require(resumed.rows.first?.collection)
        let versions = partial.input.members.map(\.resource.content.reference)
        #expect(saved.result.request == collection)
        #expect(saved.current.members.map(\.target) == versions.map { .resource(.fixed($0)) })
        #expect(fresh.tasks.commandDraft == "Keep later input" && fresh.resources?.items.count == 2)
        #expect(effects == partial.items.map { .beforeMember($0.member.id) })
        #expect(!fresh.invokeFiles(.openCollection, input: .init(batch: partial.input.reference)))
        await fresh.collections?.work?.value
        #expect(fresh.collections?.editing == saved.current.reference.object)
        let member = partial.input.members[0]
        try #require(fresh.invokeFiles(.open, input: .init(batch: partial.input.reference, member: member.id)))
        await fresh.resourcePreviewWork?.value
        #expect(fresh.resourcePreview?.read?.bytes == f.bytes && fresh.resourcePreview?.reference == .fixed(versions[0]))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: withoutSource))
        let latest = try f.disk.slot.openExisting()
        defer { try? latest.store.close() }
        let resources = try latest.store.listResources(limit: 10), collections = try latest.store.listCollections(limit: 10)
        #expect(Set(resources.items.map(\.content.reference)) == Set(versions))
        #expect(collections.items == [saved.current])
    }

    @Test func lostCollectionReplyIsDiscoveredWithoutAnInputCapabilityAndPlainImportNeverCollects() async throws {
        let f = try OrdinaryClipboardFilesFixture()
        defer { f.close() }
        var publications: [FileImportBatchRef] = []
        f.source.observePublication = { stage in
            if case .afterCollection(let reference) = stage {
                publications.append(reference)
                throw OrdinaryFilePublicationProbe.failed
            }
        }
        let noSource = f.session(withSource: false), empty = try await f.open(noSource, create: true)
        #expect(empty.clipboard == nil && empty.registry.action(for: "clipboard.observe-files") == nil)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: noSource))
        let session = f.session(), workspace = try await f.open(session, create: false)
        let files = try #require(workspace.clipboard?.files)
        let urls = try f.seedPair()
        let observation = try await f.observe(workspace)
        let ordinary = "/clipboard import-files --observation \(observation)"
        workspace.tasks.commandDraft = "Unrelated input"
        #expect(!workspace.submit(ordinary)); await files.work?.value
        let plain = try #require(files.rows.first)
        #expect(plain.collection == nil && plain.input.collectionRequest == nil)
        #expect(plain.items.map(\.member.resource.content.filename) == ["Z first.txt", "A second.txt"])
        #expect(Set(plain.input.members.map(\.resource.content.reference.object)).count == 2)
        #expect(Set(plain.input.members.map(\.resource.content.digest)).count == 1 && workspace.resources?.items.count == 2)
        #expect(workspace.tasks.commandDraft == "Unrelated input" && workspace.collections?.items.isEmpty == true)

        let collect = "/clipboard import-and-collect --observation \(observation) --title \"Unacknowledged collection\""
        workspace.tasks.commandDraft = collect
        #expect(!workspace.submit(collect)); await files.work?.value
        let batch = try #require(files.rows.first { $0.input.collectionRequest != nil })
        #expect(batch.collection == nil && files.messageKey == "clipboard.files.uncertain")
        #expect(workspace.tasks.commandDraft == collect && files.canClose)
        for url in urls { try FileManager.default.removeItem(at: url) }
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        let reopened = try await f.open(noSource, create: false), recovery = try #require(reopened.clipboard?.files)
        #expect(!recovery.hasSource && reopened.clipboard?.hasObservationSource == false)
        #expect(reopened.registry.action(for: "clipboard.observe-files") == nil)
        #expect(reopened.registry.action(for: "clipboard.observe-text") == nil)
        #expect(reopened.registry.action(for: "clipboard.conversion-resolve") != nil)
        #expect(!reopened.submit("/clipboard file-resolve --batch \(batch.input.reference.batch)")); await recovery.work?.value
        let saved = try #require(recovery.rows.first?.collection)
        #expect(saved.current.members.map(\.target) == batch.input.members.map { .resource(.current($0.resource.content.reference.object)) })
        #expect(publications == [batch.input.reference] && reopened.resources?.items.count == 4)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: noSource))
        let result = try f.disk.slot.openExisting()
        defer { try? result.store.close() }
        let resources = try result.store.listResources(limit: 10), collections = try result.store.listCollections(limit: 10)
        #expect(resources.items.count == 4 && collections.items.count == 1)
        #expect(try f.managedBlobCount() == 1)
    }

    @Test func sourceReplacementStopsTheOriginalBatchAndRetiredActionsDoNotTouchTheBoard() async throws {
        let f = try OrdinaryClipboardFilesFixture()
        defer { f.close() }
        let session = f.session(), workspace = try await f.open(session, create: true)
        let clipboard = try #require(workspace.clipboard), files = try #require(clipboard.files)
        let urls = try f.seedPair()
        let observation = try await f.observe(workspace)
        try FileManager.default.removeItem(at: urls[1])
        try Data("Replacement content".utf8).write(to: urls[1], options: .withoutOverwriting)
        let original = "/clipboard import-and-collect --observation \(observation) --title \"Must not publish\""
        workspace.tasks.commandDraft = original
        #expect(!workspace.submit(original)); await files.work?.value
        let partial = try #require(files.rows.first)
        #expect(partial.items.map { $0.outcome != nil } == [true, false] && partial.collection == nil)
        #expect(files.messageKey == "clipboard.files.stopped" && workspace.tasks.commandDraft == original)
        try await verifyRetirement(partial, clipboard: clipboard, workspace: workspace, session: session, fixture: f)
    }

    private func verifyRetirement(_ partial: FileImportBatchSnapshot, clipboard: CoreClipboardSession,
                                  workspace: CoreWorkspaceSession, session: OrdinaryLibraryWorkspaceSession,
                                  fixture f: OrdinaryClipboardFilesFixture) async throws {
        let files = try #require(clipboard.files), previousFeedback = files.onFeedback
        let actions = try [CoreClipboardFilesOperation.sample, .observe, .open, .retry].map {
            try #require(workspace.registry.action(for: .init($0.id)) as? CoreClipboardFilesAction)
        }
        var rejectedClose: Bool?
        files.onFeedback = { key in
            if key == "clipboard.files.processing" {
                rejectedClose = !OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session)
            }
            previousFeedback?(key)
        }
        try files.reload()
        #expect(rejectedClose == true && session.workspace === workspace && !clipboard.isRetired)
        await files.work?.value
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        let fresh = try await f.open(session, create: false)
        let contentsBefore = try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted(), boardAge = f.board.changeCount
        fresh.tasks.commandDraft = "Keep new workspace input"
        let payload = CoreClipboardFilesActionInput(batch: partial.input.reference, member: partial.items[0].member.id)
        for action in actions { #expect(!action.invoke(payload).success) }
        #expect(throws: CoreClipboardFailure.unavailable) { try files.recover(partial.input.reference, retry: true) }
        #expect(files.work == nil && files.isRetired && clipboard.isRetired)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted() == contentsBefore)
        #expect(f.board.changeCount == boardAge && fresh.resourcePreview == nil && fresh.tasks.commandDraft == "Keep new workspace input")
        let currentFiles = try #require(fresh.clipboard?.files)
        try currentFiles.recover(partial.input.reference, retry: true)
        await currentFiles.work?.value
        #expect(currentFiles.rows.first?.items.map { $0.outcome != nil } == [true, false])
        #expect(currentFiles.rows.first?.collection == nil && currentFiles.messageKey == "clipboard.files.stopped")
        #expect(!fresh.submit("/clipboard sample-files")); await currentFiles.work?.value
        let current = try #require(currentFiles.observations.first?.input.observation)
        #expect(!fresh.submit("/clipboard import-files --observation \(current)")); await currentFiles.work?.value
        #expect(currentFiles.rows.contains { $0.input.observation == current && $0.items.allSatisfy { $0.outcome != nil } })
        #expect(fresh.resources?.items.count == 4 && f.board.changeCount != boardAge)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
    }
}

private enum OrdinaryFilePublicationProbe: Error { case failed }

@MainActor final class OrdinaryClipboardFilesFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let board: NSPasteboard
    let root: URL
    var source: OrdinaryClipboardFilesSource
    let bytes = Data("Owned file import / 自有合成文件".utf8)

    init() throws {
        disk = try OrdinaryLibraryWorkspaceFixture()
        let identifier = try #require(Bundle.main.bundleIdentifier)
        let descriptor = try InteractiveQASessionDescriptor.create(identifier: identifier, sessionID: UUID(),
            temporary: disk.libraryRoot.deletingLastPathComponent())
        source = try .init(testSession: descriptor)
        root = try descriptor.resourceSources()
        board = NSPasteboard(name: .init(source.boardName))
    }

    func close() { board.releaseGlobally() }

    func session(withSource: Bool = true) -> OrdinaryLibraryWorkspaceSession {
        .init(slot: disk.slot, clipboardFilesSource: withSource ? source : nil)
    }

    func open(_ session: OrdinaryLibraryWorkspaceSession, create: Bool) async throws -> CoreWorkspaceSession {
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(create ? "/library create" : "/library open", in: session))
        await session.work?.value
        return try #require(session.workspace)
    }

    func seedPair() throws -> [URL] {
        let urls = try ["Z first.txt", "A second.txt"].map { name in
            let url = root.appendingPathComponent(name)
            try bytes.write(to: url, options: .withoutOverwriting)
            return url
        }
        let items = try urls.map { url in
            let item = NSPasteboardItem()
            try #require(item.setData(Data(url.absoluteString.utf8), forType: .fileURL))
            return item
        }
        board.clearContents()
        try #require(board.writeObjects(items))
        return urls
    }

    func observe(_ workspace: CoreWorkspaceSession) async throws -> UUID {
        #expect(!workspace.submit("/clipboard observe-files"))
        let files = try #require(workspace.clipboard?.files)
        await files.work?.value
        return try #require(files.observations.first?.input.observation)
    }

    func managedBlobCount() throws -> Int {
        let base = disk.libraryRoot.appendingPathComponent("AreaChain-Local").appendingPathComponent("Libraries")
        let library = try #require(FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("Library-") })
        return try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("tasks.sqlite.resources").path)
            .filter { $0.hasPrefix("blob-") }.count
    }
}

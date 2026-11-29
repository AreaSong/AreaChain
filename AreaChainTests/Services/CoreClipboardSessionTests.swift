import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardSessionTests {
    @Test func observationFreezesOriginalBytesAndEveryObservationHasIndependentIdentity() throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        let bytes = try f.base.image(), item = NSPasteboardItem(); item.setData(bytes, forType: .png)
        f.board.clearContents(); #expect(f.board.writeObjects([item]))
        try f.clipboard.observe(sample: false); try f.clipboard.observe(sample: false)
        #expect(f.clipboard.observations.count == 2)
        #expect(f.clipboard.observations[0].id != f.clipboard.observations[1].id)
        f.board.clearContents()
        #expect(f.clipboard.observations.allSatisfy { $0.bytes == bytes && $0.mediaType == "image/png" })
        #expect(throws: CoreClipboardFailure.unsupported) { try f.clipboard.observe(sample: false) }
        #expect(throws: CoreClipboardFailure.unavailable) { try CoreClipboardObservationReader(name: NSPasteboard.Name.general.rawValue) }
        #expect(throws: CoreClipboardFailure.unavailable) { try CoreClipboardObservationReader(name: nil) }
    }
    @Test func completeCommandAndButtonPreserveIndependentResourcesThenFixedReferenceSurvivesHistoryClearAndReopen() async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.observe()
        let source = try #require(f.clipboard.observations.first)
        let command = "/clipboard retain --observation \(source.id.uuidString) --name \"Kept A\""
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.clipboard.work?.value
        #expect(f.base.task.session.commandBuffer.text.isEmpty)
        #expect(!f.workspace.invokeClipboard(.retain, input: .init(observation: source.id, name: "Kept B")))
        await f.clipboard.work?.value
        let a = try f.base.resources.readTarget(.name("Kept A")), b = try f.base.resources.readTarget(.name("Kept B"))
        #expect(a.metadata.reference.object != b.metadata.reference.object && a.content.digest == b.content.digest)
        #expect(f.submit("/record create --title \"Clipboard record\""))
        #expect(f.submit("/content reference-add \"Clipboard record\" --owner record --to \"Kept A\" --to-owner resource --version \(a.content.reference.contentRevision.rawValue.uuidString)"))
        #expect(!f.submit("/content reference-add \"Missing record\" --owner record --to \"Kept A\" --to-owner resource"))
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 2)
        #expect(f.workspace.invokeClipboard(.clear)); #expect(f.clipboard.observations.isEmpty)
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let saved = try reopened.readRecordTarget(.name("Clipboard record"))
        let relation = try #require(saved.document.blocks.compactMap { block -> RelationRef? in
            if case .reference(_, let relation) = block.content { return relation }; return nil
        }.first)
        #expect(relation.target == .fixed(a.content.reference))
        #expect(try reopened.openResource(relation.target).bytes == source.bytes)
        let fresh = CoreClipboardSession(port: reopened, library: f.base.task.library, commandBuffer: .init(), reader: f.reader)
        try fresh.reload(); await fresh.work?.value
        #expect(fresh.retentions.count == 2 && fresh.verified.isEmpty)
        let ref = try #require(fresh.retentions.first?.input.reference)
        #expect(throws: CoreClipboardFailure.invalidTarget) { try fresh.published(ref) }
        try fresh.recover(ref, retry: true); await fresh.work?.value
        #expect(fresh.verified.contains(ref) && fresh.canClose)
        #expect(try reopened.listResources(limit: 10).items.count == 2)
    }
    @Test func publicationFailureKeepsPreparedMappingAndOriginalRetryPreservesNewInput() async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        f.port.setMode(.failPublish); try f.observe()
        let source = try #require(f.clipboard.observations.first)
        let original = "/clipboard retain --observation \(source.id) --name \"Frozen\""
        f.base.task.session.commandBuffer.text = original
        #expect(!f.workspace.submit(original)); await f.clipboard.work?.value
        let ref = try #require(f.clipboard.pending.keys.first)
        #expect(f.clipboard.verified.isEmpty && f.clipboard.canClose)
        #expect(try f.base.task.store.listResources(limit: 10).items.isEmpty)
        f.port.setMode(.normal)
        f.base.task.session.commandBuffer.text = "later input"
        try f.clipboard.recover(ref, retry: true); await f.clipboard.work?.value
        #expect(f.clipboard.pending.isEmpty && f.clipboard.verified.contains(ref))
        #expect(f.base.task.session.commandBuffer.text == "later input")
        let saved = try f.base.resources.readTarget(.name("Frozen"))
        #expect(try f.base.task.store.openResource(.fixed(saved.content.reference)).bytes == source.bytes)
    }
    @Test(arguments: [CoreClipboardFaultPort.Mode.wrongPreparedRef, .wrongPreparedHeader, .wrongReceiptContent, .wrongReceiptRef])
    func foreignPreparedOrReceiptNeverAcknowledgesOriginalOrReportsPublication(mode: CoreClipboardFaultPort.Mode) async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        f.port.setMode(mode); try f.observe()
        let source = try #require(f.clipboard.observations.first), buffer = f.base.task.session.commandBuffer
        let command = "/clipboard retain --observation \(source.id) --name \"Original\""
        buffer.text = command; #expect(!f.workspace.submit(command)); await f.clipboard.work?.value
        #expect(!f.clipboard.pending.isEmpty && f.clipboard.verified.isEmpty && buffer.text == command)
        if mode == .wrongPreparedHeader || mode == .wrongPreparedRef {
            #expect(!f.clipboard.canClose && f.port.publishCalls == 0)
            #expect(throws: CoreClipboardFailure.busy) { try f.clipboard.clearHistory() }
        }
        f.port.setMode(.normal)
        let ref = try #require(f.clipboard.pending.keys.first)
        try f.clipboard.recover(ref, retry: true); await f.clipboard.work?.value
        #expect(f.clipboard.verified.contains(ref))
    }
    @Test(arguments: [CoreClipboardFaultPort.Mode.duplicatePage, .foreignCursor, .wrongPagePublication])
    func malformedPageCannotOverwriteVerifiedRowsOrAcknowledgeInput(mode: CoreClipboardFaultPort.Mode) async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.observe(); try f.clipboard.retain(try #require(f.clipboard.observations.first?.id), name: "Known")
        await f.clipboard.work?.value
        let original = f.clipboard.retentions, ref = try #require(original.first?.input.reference)
        let fixed = try f.clipboard.published(ref)
        f.port.setMode(mode)
        let command = "/clipboard list", buffer = f.base.task.session.commandBuffer
        buffer.text = command; #expect(!f.workspace.submit(command)); await f.clipboard.work?.value
        #expect(f.clipboard.retentions == original && f.clipboard.next == nil && buffer.text == command)
        #expect(try f.clipboard.published(ref) == fixed)
    }
    @Test func wrongReadHeaderDoesNotMakeUnconfirmedPreparationDurableOrPublish() async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.observe(); f.port.setMode(.losePrepareReply)
        let id = try #require(f.clipboard.observations.first?.id)
        try f.clipboard.retain(id, name: "Original"); await f.clipboard.work?.value
        let ref = try #require(f.clipboard.pending.keys.first)
        #expect(!f.clipboard.canClose)
        f.port.setMode(.wrongReadHeader)
        try f.clipboard.recover(ref, retry: true); await f.clipboard.work?.value
        #expect(!f.clipboard.canClose && f.port.publishCalls == 0 && f.clipboard.verified.isEmpty)
        f.port.setMode(.normal); try f.clipboard.recover(ref, retry: true); await f.clipboard.work?.value
        #expect(f.clipboard.canClose && f.clipboard.pending.isEmpty)
    }
}

@MainActor final class CoreClipboardFixture {
    let base: CoreResourceWorkspaceFixture
    let reader: CoreClipboardObservationReader
    let board: NSPasteboard
    let clipboard: CoreClipboardSession
    let port: CoreClipboardFaultPort
    let workspace: CoreWorkspaceSession
    init() throws {
        base = try CoreResourceWorkspaceFixture()
        let name = "com.areachain.privacy-qa.clipboard." + UUID().uuidString
        reader = try .init(name: name); board = NSPasteboard(name: .init(name))
        port = CoreClipboardFaultPort(base.task.store)
        clipboard = .init(port: port, library: base.task.library, commandBuffer: base.task.session.commandBuffer, reader: reader)
        workspace = CoreWorkspaceSession(tasks: base.task.session, records: base.records, objects: base.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: base.resources, clipboard: clipboard)
        workspace.navigation.selectedTab = .clipboard
    }
    func observe() throws {
        let item = NSPasteboardItem(); item.setData(try base.image(), forType: .png)
        board.clearContents(); guard board.writeObjects([item]) else { throw CoreClipboardFailure.unavailable }
        try clipboard.observe(sample: false)
    }
    func submit(_ source: String) -> Bool {
        base.task.session.commandBuffer.text = source
        return workspace.submit(source)
    }

    func close() { board.releaseGlobally(); base.close() }
}

import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardTextTests {
    private let literal = "  Literal 搜索词\n\n/task create \"data\"\r\n# **Markdown** e\u{301}  \n"
    @Test func originalUTF8IsOneLiteralParagraphAndNormalEditSearchClearAndReopenDoNotChangeItsSource() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let first = try f.observe(literal), second = try f.observe(literal)
        #expect(first.id != second.id && first.bytes == second.bytes)
        #expect(throws: CoreClipboardFailure.invalidTarget) { try f.clipboard.retain(second.id, name: "Wrong kind") }
        let command = "/clipboard retain-record --observation \(second.id) --name \"Literal record\""
        f.base.task.session.commandDraft = command; #expect(!f.workspace.submit(command)); await f.records.work?.value
        let row = try #require(f.records.rows.first), ref = row.input.reference
        let stored = try f.base.task.store.readRecordTarget(.name("Literal record"))
        #expect(Data(try CoreClipboardTextFixture.text(stored).utf8) == Data(literal.utf8))
        #expect(row.input.sourceBytes == Data(literal.utf8) && f.base.task.session.commandDraft.isEmpty)
        #expect(try f.base.task.store.listTasks(limit: 10, after: nil).items.isEmpty)
        #expect(f.workspace.invokeClipboard(.recordOpen, input: .init(request: ref)))
        let draft = try #require(f.base.records.activeDraft), edited = literal + "edited text"
        try draft.document.stage(CorePlainTextDocumentInput.edits(edited, in: draft.document.document))
        #expect(f.base.records.save(draft))
        try f.records.recover(ref, retry: true); await f.records.work?.value
        #expect(Data(try CoreClipboardTextFixture.text(f.base.records.readTarget(.name("Literal record"))).utf8) == Data(edited.utf8))
        #expect(f.workspace.invokeClipboard(.recordOpen, input: .init(request: ref)))
        let currentDraft = try #require(f.base.records.activeDraft)
        let currentBlock = try #require(currentDraft.document.document.blocks.first)
        guard case .paragraph(let currentText) = currentBlock.content else { throw CoreClipboardFailure.invalidTarget }
        #expect(Data(currentText.utf8) == Data(edited.utf8))
        #expect(f.workspace.invokeSearch(.query, input: .init(text: "搜索词")))
        await f.workspace.search?.pendingOperation?.value
        #expect(f.workspace.search?.items.count == 1)
        f.workspace.cancelSearchBeforeStoreClose()
        #expect(f.workspace.invokeClipboard(.clear)); #expect(f.clipboard.observations.isEmpty)
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        #expect(Data(try CoreClipboardTextFixture.text(reopened.readRecordTarget(.name("Literal record"))).utf8) == Data(edited.utf8))
        let recovered = try #require(try reopened.readClipboardRecord(ref))
        #expect(recovered.input.sourceBytes == Data(literal.utf8) && recovered.input.request == row.input.request)
        let fresh = CoreClipboardRecords(port: reopened, library: f.base.task.library, commandBuffer: .init())
        try fresh.reload(); await fresh.work?.value
        #expect(fresh.rows.count == 1 && fresh.verified.isEmpty)
        try fresh.recover(ref, retry: true); await fresh.work?.value
        #expect(try fresh.published(ref) == stored.metadata.reference.object)
        #expect(try reopened.listRecords(limit: 10, after: nil).items.count == 1)
    }
    @Test func newExplicitRetentionCreatesIndependentRecordsWhileUnknownRetryKeepsOriginalRequestAndLaterInput() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let snapshot = try f.observe(literal)
        f.port.set(.failPublish)
        let buffer = f.base.task.session.commandBuffer, command = "/clipboard retain-record --observation \(snapshot.id) --name \"Frozen\""
        buffer.text = command; #expect(!f.workspace.submit(command)); await f.records.work?.value
        let ref = try #require(f.records.pending.keys.first)
        #expect(f.records.canClose && f.records.verified.isEmpty && !f.records.pending.isEmpty)
        buffer.text = "later input"; f.port.set(.normal)
        try f.records.recover(ref, retry: true); await f.records.work?.value
        #expect(f.records.verified.contains(ref) && f.records.pending.isEmpty && buffer.text == "later input")
        #expect(!f.workspace.invokeClipboard(.retainRecord, input: .init(observation: snapshot.id, name: "Separate")))
        await f.records.work?.value
        let rows = try f.base.task.store.listRecords(limit: 10, after: nil).items
        #expect(rows.count == 2 && Set(rows.map(\.metadata.reference.object)).count == 2)
        #expect(f.records.rows.allSatisfy { $0.input.observation.id == snapshot.id })
    }
    @Test(arguments: [CoreClipboardRecordFaultPort.Mode.prepareForeignRef, .prepareForeignInput, .prepareUnknownWrongRef,
                      .publishForeignRef, .publishWrongOutput])
    func invalidPreparationOrPublicationDoesNotAcknowledgeOrTrustForeignData(mode: CoreClipboardRecordFaultPort.Mode) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let snapshot = try f.observe(literal), buffer = f.base.task.session.commandBuffer
        f.port.set(mode)
        let command = "/clipboard retain-record --observation \(snapshot.id) --name \"Original\""
        buffer.text = command; #expect(!f.workspace.submit(command)); await f.records.work?.value
        #expect(!f.records.pending.isEmpty && f.records.verified.isEmpty && buffer.text == command)
        if [.prepareForeignRef, .prepareForeignInput, .prepareUnknownWrongRef].contains(mode) {
            #expect(!f.clipboard.canClose && f.port.publishCalls == 0)
            #expect(throws: CoreClipboardFailure.busy) { try f.clipboard.clearHistory() }
        }
        f.port.set(.normal); let ref = try #require(f.records.pending.keys.first)
        try f.records.recover(ref, retry: true); await f.records.work?.value
        #expect(f.records.verified.contains(ref))
    }
    @Test(arguments: [CoreClipboardRecordFaultPort.Mode.readForeignInput, .readWrongPublication, .resolveForeignRef, .resolveUnknownWrongRef])
    func invalidReadOrResolveKeepsOriginalUnknownRequest(mode: CoreClipboardRecordFaultPort.Mode) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let snapshot = try f.observe(literal); f.port.set(.losePrepare)
        try f.records.retain(snapshot, title: "Original"); await f.records.work?.value
        let ref = try #require(f.records.pending.keys.first)
        f.port.set(mode); try f.records.recover(ref, retry: true); await f.records.work?.value
        #expect(!f.records.pending.isEmpty && f.records.verified.isEmpty && f.port.publishCalls == 0)
        f.port.set(.normal); try f.records.recover(ref, retry: true); await f.records.work?.value
        #expect(f.records.canClose && f.records.pending.isEmpty)
    }
    @Test(arguments: [CoreClipboardRecordFaultPort.Mode.duplicatePage, .oversizedPage, .foreignCursor, .pageWrongPublication])
    func malformedPageCannotReplaceVerifiedRowsOrConsumeCommand(mode: CoreClipboardRecordFaultPort.Mode) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        try f.records.retain(f.observe(literal), title: "Known"); await f.records.work?.value
        let original = f.records.rows, ref = try #require(original.first?.input.reference), buffer = f.base.task.session.commandBuffer
        f.port.set(mode); buffer.text = "/clipboard record-list"
        #expect(!f.workspace.submit(buffer.text)); await f.records.work?.value
        #expect(f.records.rows == original && f.records.next == nil && buffer.text == "/clipboard record-list")
        #expect(try f.records.published(ref) == original[0].input.record.metadata.reference.object)
    }
}

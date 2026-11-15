import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardRichIntegrationTests {
    @Test func actualLosslessHTMLCompleteCommandCreatesStructuredRecordAndFixedOriginalWithoutSecondConfirmation() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let data = Data("<h1>Heading</h1><p>literal /task create</p><ul><li>One<li>Two</ul><table><tr><td>A<td>B</table>".utf8)
        let rich = try installRichHTML(f, bytes: data)
        let source = try #require(f.clipboard.observations.first), buffer = f.base.task.session.commandBuffer
        let command = "/clipboard convert --observation \(source.id) --name \"Structured HTML\""
        buffer.text = command; #expect(!f.workspace.submit(command)); await rich.work?.value
        let row = try #require(rich.rows.first), ref = row.proposal.reference
        #expect(!row.proposal.isBlocked && row.proposal.lossIDs.isEmpty && row.acceptedLossIDs == [] && buffer.text.isEmpty)
        #expect(rich.verified.contains(ref) && f.workspace.invokeRich(.open, input: .init(request: ref)))
        let created = try f.base.records.readTarget(.name("Structured HTML"))
        #expect(created.document.relations.first?.target == .fixed(row.proposal.source.reference))
        #expect(try f.base.task.store.openResource(.fixed(row.proposal.source.reference)).bytes == data)
        let tableBlock = try #require(created.document.blocks.first { if case .table = $0.content { return true }; return false })
        guard case .table(let table) = tableBlock.content else { throw CoreClipboardFailure.invalidTarget }
        let firstRow = try #require(table.rows.first), column = try #require(table.columns.first)
        let position = BodyLocation.Position.tableCell(block: tableBlock.id, row: firstRow.id, column: column)
        #expect(f.workspace.open(.current(created.metadata.reference.object), position: position))
        #expect(f.workspace.preview?.document.location == position)
        f.workspace.dismissPreview()
        let draft = try #require(f.base.records.activeDraft)
        try draft.document.stage(.table(tableBlock.id, .setCell(row: firstRow.id, column: column, text: "edited cell 中文")))
        #expect(f.base.records.save(draft))
        try rich.recover(ref, retry: true); await rich.work?.value
        #expect(try f.base.records.readTarget(.name("Structured HTML")).document.text(at: .init(owner: created.metadata.reference.object,
            position: position)) == "edited cell 中文")
        #expect(f.workspace.invokeClipboard(.clear))
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let fresh = CoreClipboardRichSession(port: reopened, resources: reopened, clipboard: f.clipboard,
            decoder: { _, _ in throw CoreClipboardFailure.unavailable })
        try fresh.reload(); await fresh.work?.value; try fresh.recover(ref, retry: true); await fresh.work?.value
        #expect(try fresh.published(ref) == created.metadata.reference.object)
        #expect(try reopened.listRecords(limit: 10, after: nil).items.count == 1)
        #expect(try reopened.openResource(.fixed(row.proposal.source.reference)).bytes == data)
    }
    @Test func actualLossyHTMLRequiresExactLossCommandAndKeepsOriginalWhenConsentIsMissing() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let rich = try installRichHTML(f, bytes: Data("<p><b>Bold</b><img src='https://synthetic.invalid/not-fetched.png'></p>".utf8))
        let source = try #require(f.clipboard.observations.first)
        #expect(!f.workspace.invokeRich(.convert, input: .init(observation: source.id, name: "Lossy HTML")))
        await rich.work?.value
        let row = try #require(rich.rows.first), ref = row.proposal.reference
        #expect(!row.proposal.isBlocked && !row.proposal.lossIDs.isEmpty && row.acceptedLossIDs == nil)
        #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.isEmpty)
        #expect(!f.workspace.invokeRich(.accept, input: .init(request: ref, losses: ["wrong.loss"])))
        let command = "/clipboard accept-conversion --request \(ref.request.rawValue) --invocation \(ref.invocation.rawValue) --losses \(row.proposal.lossIDs.sorted().joined(separator: ","))"
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await rich.work?.value
        #expect(rich.verified.contains(ref) && f.base.task.session.commandBuffer.text.isEmpty)
        #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.count == 1)
        #expect(try f.base.task.store.listTasks(limit: 10, after: nil).items.isEmpty)
    }
}

@MainActor @discardableResult
func installRichHTML(_ fixture: CoreClipboardTextFixture, bytes: Data) throws -> CoreClipboardRichSession {
    let item = NSPasteboardItem(); item.setData(bytes, forType: .html)
    fixture.board.clearContents(); try #require(fixture.board.writeObjects([item]))
    try fixture.clipboard.observeOriginal(.html, sample: false)
    let rich = CoreClipboardRichSession(port: fixture.base.task.store, resources: fixture.base.task.store, clipboard: fixture.clipboard,
        decoder: { try CoreClipboardRichDecoder.decode(bytes: $0, mediaType: $1) })
    fixture.workspace.installClipboardRich(rich); return rich
}

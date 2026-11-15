import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardRichRTFIntegrationTests {
    @Test(arguments: [false, true])
    func originalRTFConvertLossChoiceEditAndRequestRecoveryKeepTheStructuredRecord(table: Bool) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let bytes = Data((table ? CoreClipboardRichRTFFixtures.table : CoreClipboardRichRTFFixtures.list(decimal: true)).utf8)
        let item = NSPasteboardItem(); item.setData(bytes, forType: .rtf)
        f.board.clearContents(); try #require(f.board.writeObjects([item]))
        try f.clipboard.observeOriginal(.rtf, sample: false)
        let source = try #require(f.clipboard.observations.first), counter = RTFParserCounter()
        let port = CoreClipboardRichFaultPort(f.base.task.store); port.set(.losePrepare)
        let rich = CoreClipboardRichSession(port: port, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { bytes, media in counter.hit(); return try CoreClipboardRichDecoder.decode(bytes: bytes, mediaType: media) })
        f.workspace.installClipboardRich(rich)
        let buffer = f.base.task.session.commandBuffer
        let command = "/clipboard convert --observation \(source.id) --name \"RTF structure\""
        buffer.text = command; #expect(!f.workspace.submit(command)); await rich.work?.value
        let ref = try #require(rich.pending.keys.first)
        #expect(!rich.canClose && counter.value == 1)
        let original = try #require(f.base.task.store.readClipboardRich(ref)?.proposal)
        #expect(original.observation == source.observation)
        port.set(.normal); buffer.text = "later literal /task create"
        try rich.recover(ref, retry: true); await rich.work?.value
        #expect(buffer.text == "later literal /task create" && counter.value == 1)
        if table {
            #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.isEmpty)
            #expect(throws: ResourceValidation.invalidMetadata) { try rich.accept(ref, lossIDs: []) }
            let accept = "/clipboard accept-conversion --request \(ref.request.rawValue) --invocation \(ref.invocation.rawValue) --losses \(original.lossIDs.sorted().joined(separator: ","))"
            buffer.text = accept; #expect(!f.workspace.submit(accept)); await rich.work?.value
        }
        #expect(rich.verified.contains(ref) && counter.value == 1)
        #expect(f.workspace.invokeRich(.open, input: .init(request: ref)))
        let created = try f.base.records.readTarget(.name("RTF structure"))
        #expect(created.document.relations.first?.target == .fixed(original.source.reference))
        let content = try #require(created.document.blocks.first { if case .reference = $0.content { false } else { true } })
        let draft = try #require(f.base.records.activeDraft)
        if case .table(let value) = content.content {
            let row = try #require(value.rows.first), column = try #require(value.columns.first)
            try draft.document.stage(.table(content.id, .setCell(row: row.id, column: column, text: "edited cell 中文")))
        } else {
            #expect(content.content == .listItem(marker: .numbered(3), text: "One 中文\n"))
            try draft.document.stage(.replaceText(content.id, "edited list 中文"))
        }
        #expect(f.base.records.save(draft))
        let edited = try f.base.records.readTarget(.name("RTF structure"))
        try rich.recover(ref, retry: true); await rich.work?.value
        #expect(counter.value == 1)
        #expect(f.workspace.invokeClipboard(.clear))
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let fresh = CoreClipboardRichSession(port: reopened, resources: reopened, clipboard: f.clipboard,
            decoder: { _, _ in throw CoreClipboardFailure.unavailable })
        try fresh.reload(); await fresh.work?.value; try fresh.recover(ref, retry: true); await fresh.work?.value
        #expect(try fresh.published(ref) == created.metadata.reference.object)
        #expect(try reopened.readRecordTarget(.name("RTF structure")).document == edited.document)
        #expect(try reopened.openResource(.fixed(original.source.reference)).bytes == bytes)
        #expect(try reopened.listRecords(limit: 10, after: nil).items.count == 1)
        #expect(try reopened.readClipboardRich(ref)?.proposal == original)
    }
}

private final class RTFParserCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func hit() { lock.withLock { count += 1 } }
}

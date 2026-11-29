import AppKit
import ApplicationCore
import CoreContracts
import CryptoKit
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardOriginalTests {
    @Test(arguments: CoreClipboardOriginalFormat.allCases)
    func explicitSelectionUsesOnlyTheDeclaredOriginalDataAndLeavesPNGAndPlainTextIndependent(format: CoreClipboardOriginalFormat) throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        let item = NSPasteboardItem(), png = try f.base.image()
        let html = try CoreClipboardObservationReader.sampleBytes(.html), rtf = Data([0x7b, 0x5c, 0x72, 0x74, 0x66, 0x31, 0x20, 0xe9, 0x7d])
        item.setData(html, forType: .html); item.setData(rtf, forType: .rtf)
        item.setData(png, forType: .png); item.setString("Independent plain text / 独立文字", forType: .string)
        f.board.clearContents(); #expect(f.board.writeObjects([item]))
        let first = try f.reader.observeOriginal(format), second = try f.reader.observeOriginal(format)
        #expect(first.bytes == (format == .html ? html : rtf) && first.id != second.id)
        #expect(first.observation.representation == format.type.rawValue && first.mediaType == format.mediaType && first.text == nil)
        #expect(first.observation.digest == SHA256.hash(data: first.bytes).map { String(format: "%02x", $0) }.joined())
        #expect(try f.reader.observe().bytes == png)
        #expect(try f.reader.observe(text: true).text == "Independent plain text / 独立文字")
        f.board.clearContents(); #expect(first.bytes == second.bytes)
    }

    @Test(arguments: CoreClipboardOriginalFormat.allCases)
    func completeArchiveCommandsKeepFixedResourceBytesAfterHistoryClearAndRealStoreReopen(format: CoreClipboardOriginalFormat) async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        let unrelatedInput = "Keep a different visible draft"
        f.base.task.session.commandBuffer.text = unrelatedInput
        #expect(f.workspace.submit("/clipboard sample-original --format \(format.rawValue)"))
        #expect(f.base.task.session.commandBuffer.text == unrelatedInput)
        let source = try #require(f.clipboard.observations.first)
        #expect(source.bytes == (try CoreClipboardObservationReader.sampleBytes(format)))
        let count = f.clipboard.observations.count
        #expect(!f.workspace.submit("/clipboard observe-original"))
        #expect(!f.workspace.submit("/clipboard observe-original --format unknown"))
        #expect(f.base.task.session.commandBuffer.text == unrelatedInput)
        #expect(f.clipboard.observations.count == count)
        #expect(throws: CoreClipboardFailure.invalidTarget) { try f.clipboard.retain(source.id, name: "Not a PNG") }
        let command = "/clipboard retain-original --observation \(source.id) --name \"Original \(format.rawValue)\""
        #expect(!f.submit(command)); await f.clipboard.work?.value
        #expect(f.base.task.session.commandBuffer.text.isEmpty)
        let saved = try f.base.resources.readTarget(.name("Original " + format.rawValue))
        #expect(saved.content.mediaType == format.mediaType && saved.content.filename == format.filename)
        #expect(try f.base.task.store.openResource(.fixed(saved.content.reference)).bytes == source.bytes)
        #expect(f.submit("/record create --title \"Archive reference\""))
        let version = saved.content.reference.contentRevision.rawValue.uuidString
        #expect(f.submit("/content reference-add \"Archive reference\" --owner record --to \"Original \(format.rawValue)\" --to-owner resource --version \(version)"))
        #expect(f.workspace.invokeClipboard(.clear)); #expect(f.clipboard.observations.isEmpty)
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let record = try reopened.readRecordTarget(.name("Archive reference"))
        let relation = try #require(record.document.blocks.compactMap { block -> RelationRef? in
            if case .reference(_, let relation) = block.content { return relation }; return nil
        }.first)
        #expect(relation.target == .fixed(saved.content.reference))
        #expect(try reopened.openResource(relation.target).bytes == source.bytes)
        let fresh = CoreClipboardSession(port: reopened, library: f.base.task.library, commandBuffer: .init(), reader: f.reader)
        try fresh.reload(); await fresh.work?.value
        let ref = try #require(fresh.retentions.first?.input.reference)
        try fresh.recover(ref, retry: true); await fresh.work?.value
        try fresh.recover(ref, retry: true); await fresh.work?.value
        #expect(try fresh.published(ref) == saved.content.reference)
        #expect(try reopened.listResources(limit: 10).items.count == 1)
    }

    @Test func missingEmptyOversizedAndChangedRepresentationsNeverBecomeObservations() throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        let item = NSPasteboardItem(); item.setString("Only plain text", forType: .string)
        f.board.clearContents(); #expect(f.board.writeObjects([item]))
        #expect(throws: CoreClipboardFailure.unsupported) { try f.reader.observeOriginal(.html) }
        for bytes in [Data(), Data(repeating: 0, count: ResourceStageInput.maximumInlineByteCount + 1)] {
            #expect(throws: CoreClipboardFailure.unsupported) {
                try CoreClipboardObservationReader.freezeOriginal(data: bytes, format: .html, capturedAt: .now)
            }
        }
        let original = NSPasteboardItem(); original.setData(Data([1, 2, 3]), forType: .html)
        f.board.clearContents(); #expect(f.board.writeObjects([original]))
        let board = f.board
        let reader = try CoreClipboardObservationReader(name: f.reader.name, originalData: { item, type in
            let bytes = item.data(forType: type); board.clearContents(); board.setString("Changed synthetic value", forType: .string); return bytes
        })
        #expect(throws: CoreClipboardFailure.changed) { try reader.observeOriginal(.html) }
        #expect(f.clipboard.observations.isEmpty && f.clipboard.pending.isEmpty)
        #expect(try f.base.task.store.listResources(limit: 10).items.isEmpty)
    }

    @Test(arguments: [CoreClipboardFaultPort.Mode.losePrepareReply, .failPublish])
    func unknownArchiveRetriesOnlyTheOriginalFrozenRequestAfterBoardAndInputChanges(mode: CoreClipboardFaultPort.Mode) async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.clipboard.observeOriginal(.html, sample: true)
        let source = try #require(f.clipboard.observations.first)
        f.port.setMode(mode)
        let command = "/clipboard retain-original --observation \(source.id) --name \"Frozen HTML\""
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.clipboard.work?.value
        let ref = try #require(f.clipboard.pending.keys.first), frozen = try #require(f.clipboard.pending[ref]?.0)
        f.board.clearContents(); f.board.setString("Later board", forType: .string)
        f.clipboard.name = "Later name"; f.base.task.session.commandBuffer.text = "later command"
        f.port.setMode(.normal)
        try f.clipboard.recover(ref, retry: true); await f.clipboard.work?.value
        let row = try #require(f.clipboard.retentions.first)
        #expect(row.input == frozen && row.input.reference == ref)
        let fixed = try f.clipboard.published(ref)
        #expect(try f.base.task.store.openResource(.fixed(fixed)).bytes == source.bytes)
        #expect(f.base.task.session.commandBuffer.text == "later command" && f.clipboard.name == "Later name")
        try f.clipboard.recover(ref, retry: true); await f.clipboard.work?.value
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 1)
    }
}

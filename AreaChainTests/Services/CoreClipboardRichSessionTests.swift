import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardRichSessionTests {
    @Test func syntheticLosslessResultUsesOneActionToArchiveAcceptAndPublishEditableRecordWithFixedSource() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        try f.clipboard.observeOriginal(.html, sample: true)
        let source = try #require(f.clipboard.observations.first), count = RichParserCount()
        let rich = CoreClipboardRichSession(port: f.base.task.store, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { _, _ in count.hit(); return try Self.result() })
        f.clipboard.rich = rich
        try rich.convert(source.id, title: "Converted")
        await rich.work?.value
        let row = try #require(rich.rows.first)
        #expect(row.acceptedLossIDs == [] && rich.verified.contains(row.proposal.reference) && count.value == 1)
        let records = try f.base.task.store.listRecords(limit: 10, after: nil).items
        #expect(records.count == 1 && records[0].document.blocks.count == 3)
        #expect(records[0].document.relations.first?.target == .fixed(row.proposal.source.reference))
        #expect(try f.base.task.store.openResource(.fixed(row.proposal.source.reference)).bytes == source.bytes)
        #expect(rich.canClose && f.clipboard.canClose)
    }
    @Test func syntheticLossRequiresExactChoiceThenOriginalRetryAndReopenNeverReparseOrDowngradeEdits() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        try f.clipboard.observeOriginal(.html, sample: true)
        let source = try #require(f.clipboard.observations.first), count = RichParserCount()
        let rich = CoreClipboardRichSession(port: f.base.task.store, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { _, _ in count.hit(); return try Self.result(loss: true) })
        f.clipboard.rich = rich
        try rich.convert(source.id, title: "Reviewed"); await rich.work?.value
        let row = try #require(rich.rows.first), ref = row.proposal.reference
        let before = try f.base.task.store.listRecords(limit: 10, after: nil).items
        #expect(row.acceptedLossIDs == nil && before.isEmpty)
        #expect(throws: ResourceValidation.invalidMetadata) { try rich.accept(ref, lossIDs: []) }
        try rich.accept(ref, lossIDs: ["html.inline.0"]); await rich.work?.value
        #expect(rich.verified.contains(ref) && count.value == 1)
        let created = try f.base.task.store.readRecordTarget(.name("Reviewed"))
        let block = created.document.blocks[1]
        let old = created.metadata
        let edit = RecordAggregateEdit(metadata: .init(reference: .init(object: old.reference.object, revision: .fresh()), title: old.title,
            day: old.day, createdAt: old.createdAt, modifiedAt: try .init(Date().addingTimeInterval(1))), expectedRevision: old.reference.revision,
            documentContext: .init(owner: created.document.owner, expectedRevision: created.document.revision, newRevision: .fresh()),
            documentEdits: [.replaceText(block.id, "later literal edit")])
        _ = try f.base.task.store.commitRecord(.init(reference: .init(library: f.base.task.library, invocation: .fresh(), request: .fresh()),
            mutation: .edit(edit)))
        try rich.recover(ref, retry: true); await rich.work?.value
        let edited = try f.base.task.store.readRecordTarget(.name("Reviewed"))
        #expect(count.value == 1 && edited.document.blocks[1].content == .paragraph("later literal edit"))
        #expect(f.workspace.invokeClipboard(.clear))
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let fresh = CoreClipboardRichSession(port: reopened, resources: reopened, clipboard: f.clipboard,
            decoder: { _, _ in throw CoreClipboardFailure.unavailable })
        try fresh.reload(); await fresh.work?.value
        try fresh.recover(ref, retry: true); await fresh.work?.value
        #expect(try fresh.published(ref) == created.metadata.reference.object)
        #expect(try reopened.listRecords(limit: 10, after: nil).items.count == 1)
        #expect(try reopened.readRecordTarget(.name("Reviewed")).document.blocks[1].content == .paragraph("later literal edit"))
        #expect(try reopened.openResource(.fixed(row.proposal.source.reference)).bytes == source.bytes)
    }
    @Test(arguments: [CoreClipboardRichFaultPort.Mode.losePrepare, .hidePrepare])
    func lostPreparationResponseRecoversOriginalProposalAndAcknowledgesRetryWithoutDecodingAgain(mode: CoreClipboardRichFaultPort.Mode) async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        try f.clipboard.observeOriginal(.html, sample: true)
        let source = try #require(f.clipboard.observations.first), count = RichParserCount(), port = CoreClipboardRichFaultPort(f.base.task.store)
        port.set(mode)
        let rich = CoreClipboardRichSession(port: port, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { _, _ in count.hit(); return try Self.result() })
        f.clipboard.rich = rich
        try rich.convert(source.id, title: "Recovered"); await rich.work?.value
        let ref = try #require(rich.pending.keys.first)
        #expect(!rich.canClose && count.value == 1)
        port.set(.normal)
        let buffer = f.base.task.session.commandBuffer, command = "/clipboard conversion-retry"
        buffer.text = command; try rich.recover(ref, retry: true, command: buffer.capture(command))
        if mode == .losePrepare { buffer.text = "later input" }
        await rich.work?.value
        #expect(buffer.text == (mode == .losePrepare ? "later input" : ""))
        #expect(rich.canClose && rich.verified.contains(ref) && count.value == 1)
        #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.count == 1)
    }
    @Test func knownRejectionsHaveExitPathAndBadAcceptedRepliesCannotRegressTrustedRows() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        try f.clipboard.observeOriginal(.html, sample: true)
        let source = try #require(f.clipboard.observations.first), port = CoreClipboardRichFaultPort(f.base.task.store)
        let rich = CoreClipboardRichSession(port: port, resources: f.base.task.store, clipboard: f.clipboard,
            decoder: { _, _ in try Self.result(loss: true) })
        f.clipboard.rich = rich; port.set(.rejectPrepare)
        try rich.convert(source.id, title: "Rejected"); await rich.work?.value
        #expect(rich.pending.isEmpty && rich.canClose)
        port.set(.normal); try rich.convert(source.id, title: "Accepted"); await rich.work?.value
        let ref = try #require(rich.rows.first?.proposal.reference)
        port.set(.rejectAccept); try rich.accept(ref, lossIDs: ["html.inline.0"]); await rich.work?.value
        #expect(rich.canClose && rich.rows.first?.acceptedLossIDs == nil)
        port.set(.normal); try rich.accept(ref, lossIDs: ["html.inline.0"]); await rich.work?.value
        let expected = rich.rows
        port.set(.regressRead); try rich.recover(ref, retry: true); await rich.work?.value
        #expect(rich.rows == expected && rich.canClose && rich.verified.contains(ref))
        port.set(.regressPage); try rich.reload(); await rich.work?.value
        #expect(rich.rows == expected && rich.canClose && rich.verified.contains(ref))
    }
    private nonisolated static func result(loss: Bool = false) throws -> ClipboardRichResult {
        try .init(converterID: "synthetic.manual", converterVersion: "1", encoding: "fixture",
            blocks: [ContentBlock(id: .fresh(), content: .heading(level: 1, text: "Heading")),
                     ContentBlock(id: .fresh(), content: .paragraph("literal **not markdown**"))],
            issues: loss ? [.init(id: "html.inline.0", kind: .inlineFormatting, detail: "strong")] : [])
    }
}
private final class RichParserCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func hit() { lock.withLock { count += 1 } }
}

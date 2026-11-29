import AppKit
import ApplicationCore
import CoreContracts
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryWorkspaceClipboardTests {
    @Test func uncertainPreparationBlocksCloseAndRetryKeepsSameRequestAndLaterSameText() async throws {
        let board = try OrdinaryWorkspaceClipboardFixture()
        defer { board.shutdown() }
        var fault: CoreClipboardRecordFaultPort?
        let host = try board.candidate(makeRecordPort: { store in
            let wrapper = CoreClipboardRecordFaultPort(store); fault = wrapper; return wrapper
        })
        let workspace = try await board.open(host, create: true)
        let clipboard = try #require(workspace.clipboard), records = try #require(clipboard.records), port = try #require(fault)
        let failed = "/clipboard observe-text"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(failed, in: host.session))
        #expect(host.session.commandBuffer.text == failed && clipboard.observations.isEmpty)
        try board.seedText("Original clipboard text / 原文")
        try #require(OrdinaryLibraryWorkspaceFixture.submit(failed, in: host.session))
        let observation = try #require(clipboard.observations.first)
        let retain = "/clipboard retain-record --observation \(observation.id) --name \"Recovered clipboard\""
        port.set(.losePrepare)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(retain, in: host.session))
        await records.work?.value
        let ref = try #require(records.pending.keys.first)
        #expect(!clipboard.canClose && port.publishCalls == 0)
        #expect(host.session.commandBuffer.text == retain && workspace.records.items.isEmpty)
        #expect(board.delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
        #expect(host.session.workspace === workspace)

        host.session.commandBuffer.text = retain
        port.set(.normal)
        #expect(!workspace.invokeClipboard(.recordRetry, input: .init(request: ref)))
        await records.work?.value
        #expect(host.session.commandBuffer.text == retain && records.verified.contains(ref))
        #expect(port.publishCalls == 1 && workspace.records.items.count == 1)
        #expect(records.rows.first?.input.reference == ref)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func durablePublicationCanBeRecoveredAfterCloseAndOpensCurrentRecordWithoutPublishingAgain() async throws {
        let f = try OrdinaryWorkspaceClipboardFixture()
        defer { f.shutdown() }
        var fault: CoreClipboardRecordFaultPort?
        let host = try f.candidate(makeRecordPort: { store in
            let wrapper = CoreClipboardRecordFaultPort(store); fault = wrapper; return wrapper
        })
        let first = try await f.open(host, create: true)
        let clipboard = try #require(first.clipboard), records = try #require(clipboard.records), port = try #require(fault)
        try f.seedText("Original body / 原文")
        try #require(first.invokeClipboard(.observeText))
        let observation = try #require(clipboard.observations.first)
        port.set(.losePublish)
        #expect(!first.invokeClipboard(.retainRecord, input: .init(observation: observation.id, name: "History record")))
        await records.work?.value
        let ref = try #require(records.pending.keys.first)
        #expect(clipboard.canClose && records.verified.isEmpty && port.publishCalls == 1)
        let published = try first.records.readTarget(.name("History record"))
        try #require(first.invokeRecord(.open, input: .init(target: published.metadata.reference.object)))
        let editor = try #require(first.records.activeDraft)
        try editor.document.stage(CorePlainTextDocumentInput.edits("Later saved body", in: editor.document.document))
        try #require(first.records.save(editor))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))

        let reopened = try await f.open(host, create: false)
        let fresh = try #require(reopened.clipboard?.records), freshPort = try #require(fault)
        #expect(first !== reopened && first.library == reopened.library)
        #expect(!reopened.invokeClipboard(.recordList))
        await fresh.work?.value
        #expect(!reopened.invokeClipboard(.recordResolve, input: .init(request: ref)))
        await fresh.work?.value
        #expect(fresh.verified.contains(ref) && freshPort.publishCalls == 0 && reopened.records.items.count == 1)
        try #require(reopened.invokeClipboard(.recordOpen, input: .init(request: ref)))
        let current = try #require(reopened.records.activeDraft)
        #expect(try CoreClipboardTextFixture.text(current.baseline) == "Later saved body")
        #expect(current.baseline.metadata.reference.object == published.metadata.reference.object)
        #expect(fresh.rows.first?.input.sourceBytes == observation.bytes)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func oldReaderReturningAfterCloseCannotPublishOrConsumeTheNewBuffer() async throws {
        weak var candidate: OrdinaryLibraryWorkspaceHost?
        var closes = 0
        let f = try OrdinaryWorkspaceClipboardFixture(originalData: { item, type in
            if let candidate, candidate.session.execute(.close, command: nil).success { closes += 1 }
            return item.data(forType: type)
        })
        defer { f.shutdown() }
        let host = try f.candidate()
        candidate = host
        let old = try await f.open(host, create: true), former = try #require(old.clipboard)
        let oldAction = try #require(old.registry.action(for: "clipboard.observe-original") as? CoreClipboardAction)
        try f.seedOriginal(Data("<p>Old scoped observation</p>".utf8), format: .html)
        #expect(!old.invokeClipboard(.observeOriginal, input: .init(format: .html)))
        #expect(closes == 1 && host.session.workspace == nil && former.isRetired && former.observations.isEmpty)
        let current = try await f.open(host, create: false), currentClipboard = try #require(current.clipboard)
        candidate = nil
        let unrelated = "Do not clear later source"
        host.session.commandBuffer.text = unrelated
        #expect(!oldAction.invoke(.init(format: .html)).success)
        #expect(host.session.commandBuffer.text == unrelated && currentClipboard.observations.isEmpty)
        let stale = "/clipboard observe-original --format html"
        guard case .command(let syntax) = try CommandParser.parse(stale) else { throw CoreClipboardFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: [oldAction.registration])
        let step = try #require(bound.steps.first)
        old.tasks.commandBuffer.text = stale
        #expect(!(try oldAction.performCommand(step, source: stale)).success)
        #expect(old.tasks.commandBuffer.text == stale && host.session.commandBuffer.text == unrelated)
        #expect(closes == 1 && current.records.items.isEmpty && former.observations.isEmpty && currentClipboard.observations.isEmpty)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    @Test func existingPNGRetentionAndRichConversionsUseCurrentResourcesAndRecords() async throws {
        let f = try OrdinaryWorkspaceClipboardFixture()
        defer { f.shutdown() }
        let host = try f.candidate()
        let workspace = try await f.open(host, create: true)
        let clipboard = try #require(workspace.clipboard), rich = try #require(clipboard.rich), resources = try #require(workspace.resources)
        #expect(clipboard.files == nil && workspace.registry.action(for: "clipboard.import-files") == nil)
        try #require(workspace.invokeClipboard(.sample))
        let png = try #require(clipboard.observations.first)
        #expect(!workspace.invokeClipboard(.retain, input: .init(observation: png.id, name: "PNG original")))
        await clipboard.work?.value
        let original = try #require(clipboard.retentions.first)
        let pngVersion = try clipboard.published(original.input.reference)
        let pngRead = try await resources.openContent(.fixed(pngVersion))
        #expect(pngRead.bytes == png.bytes)
        try await verifyRich(.html, bytes: Data("<p>Local HTML body</p>".utf8), source: f, workspace: workspace, rich: rich)
        try await verifyRich(.rtf, bytes: Data(#"{\rtf1\ansi Local RTF body}"#.utf8), source: f, workspace: workspace, rich: rich)
        #expect(workspace.records.items.count == 2 && resources.items.count == 3)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))

        let withoutInput = f.disk.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: withoutInput)); await withoutInput.work?.value
        let reopened = try #require(withoutInput.workspace), archived = try #require(reopened.clipboard)
        let conversions = try #require(archived.rich)
        #expect(!archived.hasObservationSource && archived.files == nil)
        #expect(reopened.registry.action(for: "clipboard.convert") == nil)
        #expect(!reopened.invokeClipboard(.list)); await archived.work?.value
        #expect(archived.retentions.contains { $0.input.reference == original.input.reference })
        #expect(!reopened.invokeRich(.list)); await conversions.work?.value
        #expect(conversions.rows.count == 2)
        let proposal = try #require(conversions.rows.first?.proposal.reference)
        #expect(!reopened.invokeRich(.resolve, input: .init(request: proposal))); await conversions.work?.value
        #expect(conversions.verified.contains(proposal))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: withoutInput))
    }

    private func verifyRich(
        _ format: CoreClipboardOriginalFormat, bytes: Data, source: OrdinaryWorkspaceClipboardFixture,
        workspace: CoreWorkspaceSession, rich: CoreClipboardRichSession
    ) async throws {
        try source.seedOriginal(bytes, format: format)
        try #require(workspace.invokeClipboard(.observeOriginal, input: .init(format: format)))
        let observation = try #require(workspace.clipboard?.observations.first)
        #expect(!workspace.invokeRich(.convert, input: .init(observation: observation.id, name: "Local " + format.rawValue)))
        await rich.work?.value
        let mapping = try #require(rich.rows.first)
        let target = try rich.published(mapping.proposal.reference)
        let stored = try workspace.records.readTarget(.name("Local " + format.rawValue))
        #expect(target == stored.metadata.reference.object)
        #expect(stored.document.relations.first?.target == .fixed(mapping.proposal.source.reference))
        let reader = try #require(workspace.resources)
        let read = try await reader.openContent(.fixed(mapping.proposal.source.reference))
        #expect(read.bytes == bytes)
    }
}

@MainActor final class OrdinaryWorkspaceClipboardFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let delegate = AppDelegate()
    let board: NSPasteboard
    let reader: CoreClipboardObservationReader

    init(originalData: @escaping (NSPasteboardItem, NSPasteboard.PasteboardType) -> Data? = { $0.data(forType: $1) }) throws {
        disk = try OrdinaryLibraryWorkspaceFixture()
        let name = "com.areachain.privacy-qa.clipboard.ordinary." + UUID().uuidString
        reader = try .init(name: name, originalData: originalData)
        board = NSPasteboard(name: .init(name))
    }

    func candidate(
        preferences: AppPreferences? = nil, registry: WindowRegistry? = nil, ocrOutput: CoreResourceDeliveryPasteboard? = nil,
        deliveryTargets: OrdinaryDeliveryTargets? = nil, makeRecordPort: @escaping (any ClipboardRecordPort) -> any ClipboardRecordPort = { $0 }
    ) throws -> OrdinaryLibraryWorkspaceHost {
        let prefs: AppPreferences
        if let preferences { prefs = preferences }
        else {
            let defaults = try #require(UserDefaults(suiteName: "AreaChain.OrdinaryClipboard." + UUID().uuidString))
            prefs = AppPreferences(defaults: defaults)
        }
        return try delegate.installOrdinaryWorkspaceCandidate(slot: disk.slot, preferences: prefs,
            registry: registry ?? WindowRegistry(activationPolicyHandler: { _ in }),
            clipboardSource: .init(reader: reader, makeRecordPort: makeRecordPort), ocrOutput: ocrOutput, deliveryTargets: deliveryTargets)
    }

    func open(_ host: OrdinaryLibraryWorkspaceHost, create: Bool) async throws -> CoreWorkspaceSession {
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(create ? "/library create" : "/library open", in: host.session))
        await host.session.work?.value
        return try #require(host.session.workspace)
    }

    func seedPNG(_ data: Data) throws { try seed(data, type: .png) }
    func seedText(_ string: String) throws { try seed(Data(string.utf8), type: .string) }
    func seedOriginal(_ data: Data, format: CoreClipboardOriginalFormat) throws { try seed(data, type: format.type) }
    func shutdown() { board.releaseGlobally() }

    private func seed(_ data: Data, type: NSPasteboard.PasteboardType) throws {
        let item = NSPasteboardItem()
        item.setData(data, forType: type)
        board.clearContents()
        try #require(board.writeObjects([item]))
    }
}

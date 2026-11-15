import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreImageEditNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func fixedEditingDraftAndDurableOutputRecoveryUseTheExistingResourcePage(language: String, scheme: ColorScheme) async throws {
        let data = try await CoreImageEditNativeData(); defer { data.close() }
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: data.fixture.task, language: language, scheme: scheme, size: size, workspace: data.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("image-edit-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("image-edit-zh-dark-minimum") }
            let textEditor = try #require(host.editors.first { $0.string == "Literal /task create DATA" })
            #expect(textEditor.frame.height >= DaybookMetrics.inputHeight)
            let strings = try host.strings(identifier: "image.edit.panel")
            #expect(strings.contains(L10n.string("image.edit.title", locale: host.locale)))
            #expect(strings.contains(data.source.content.reference.contentRevision.rawValue.uuidString))
            #expect(strings.contains(data.prepared.reference.invocation.rawValue.uuidString))
            #expect(strings.contains(data.prepared.reference.request.rawValue.uuidString))
            #expect(strings.contains(L10n.string("image.edit.preparedRecord", locale: host.locale)))
            let buttons = try host.strings(role: "AXButton")
            #expect(buttons.contains(L10n.string("image.action.save-new-version", locale: host.locale)))
            #expect(buttons.contains(L10n.string("image.action.save-copy", locale: host.locale)))
            #expect(buttons.contains(L10n.string("image.action.restore-draft", locale: host.locale)))
            #expect(buttons.contains(L10n.string("image.action.resolve", locale: host.locale)))
            #expect(buttons.contains(L10n.string("image.action.retry", locale: host.locale)))
            #expect(buttons.contains(L10n.string("image.action.adopt-output", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                                "syntax.workspace.actions.bounds"], in: host.window)
            #expect(host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (scheme == .dark ? .darkAqua : .aqua))
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreImageEditNativeInputTests {
    @Test func independentRawFieldsProtectMarkedTextUndoAndDurabilityBeforeExplicitPreviewSaveAndRetryButtons() async throws {
        let data = try await CoreImageEditNativeData(); defer { data.close() }
        let host = try CoreTaskNativeHost(data: data.fixture.task, workspace: data.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let draft = try #require(data.images.activeDraft)
        let fields = SettingsButtonTestSupport.elements(host.window.contentView).compactMap { $0 as? DaybookAppKitTextField }
        let field = try #require(fields.first { $0.stringValue == "0,0,3,4" })
        try await SettingsButtonTestSupport.reveal(field, in: host.window)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        _ = field.performKeyEquivalent(with: try host.returnEvent(command: true))
        #expect(editor.hasMarkedText() && data.images.pendingReferences.isEmpty)
        #expect(draft.field(.copyName) == "Independent copy name" && draft.field(.text) == "Literal /task create DATA")
        editor.unmarkText(); try await SystemPageHost.settle(host.window)
        let baseline = editor.string, undo = try #require(editor.undoManager)
        undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText("x", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try await SystemPageHost.settle(host.window)
        #expect(draft.field(.rect) == baseline + "x" && draft.field(.copyName) == "Independent copy name")
        undo.undo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == baseline && draft.field(.rect) == baseline)
        undo.redo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == baseline + "x" && draft.field(.rect) == editor.string)
        #expect(draft.field(.copyName) == "Independent copy name" && draft.field(.text) == "Literal /task create DATA")
        let durable = await data.images.flushDrafts(); #expect(durable)
        try press("image.edit.preview.button", host); await data.images.work?.value
        #expect(draft.preview?.definition.operations == [.rotateClockwise90])
        try press("image.edit.save.button", host); await data.images.work?.value
        _ = await data.images.flushDrafts()
        let current = try data.fixture.task.store.readResource(data.source.metadata.reference.object)
        #expect(data.images.messageKey == "image.edit.saved" && current?.content.reference != data.source.content.reference)
        let fixed = try data.fixture.task.store.openResource(.fixed(data.source.content.reference))
        #expect(fixed.content == data.source.content)
        try press("image.edit.retry." + data.prepared.reference.request.rawValue.uuidString, host)
        await data.images.work?.value
        let first = try data.fixture.task.store.listResources(limit: 10, after: nil)
        try press("image.edit.retry." + data.prepared.reference.request.rawValue.uuidString, host)
        await data.images.work?.value
        let second = try data.fixture.task.store.listResources(limit: 10, after: nil)
        #expect(first.items.count == 2 && second.items.count == 2 && data.images.messageKey == "image.edit.savedDraftConflict")
        let recovered = try data.fixture.task.store.readImageEdit(data.prepared.reference)
        switch recovered?.publication {
        case .committed, .alreadyCommitted: break
        default: Issue.record("Expected the original copy request to have a real committed receipt")
        }
        #expect(draft.field(.rect) == baseline + "x" && draft.field(.copyName) == "Independent copy name")
    }
    private func press(_ identifier: String, _ host: CoreTaskNativeHost) throws {
        let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        })
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try #require(node.responds(to: selector)); _ = node.perform(selector)
    }
}

@MainActor private final class CoreImageEditNativeData {
    let fixture: CoreResourceWorkspaceFixture
    let images: CoreImageEditSession
    let workspace: CoreWorkspaceSession
    let source: ResourceSnapshot
    let prepared: ImageEditSnapshot
    init() async throws {
        fixture = try CoreResourceWorkspaceFixture()
        let bytes = try CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["IMAGE EDIT QA"], width: 320, height: 160))
        source = try await fixture.importFile(fixture.file("native-edit.png", bytes), name: "Image editor / 图片编辑")
        let publication = CoreImageEditPublication(port: fixture.task.store)
        images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, publications: publication, draftPersistence: .init(port: fixture.task.store))
        workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, imageEdits: images)
        try images.open(source.content.reference); await images.work?.value; await workspace.resourcePreviewWork?.value
        let draft = try #require(images.activeDraft)
        try images.append(.rotateClockwise90)
        draft.setField(.rect, "0,0,3,4"); draft.setField(.color, "0,0,0,255")
        draft.setField(.text, "Literal /task create DATA"); draft.setField(.copyName, "Independent copy name")
        draft.setField(.font, "Helvetica"); draft.setField(.size, "16")
        let flushed = await images.flushDrafts(); try #require(flushed)
        try images.preview(); await images.work?.value
        let output = try #require(draft.preview)
        let operation = try CoreImageEditSavePreparation.operation(draft.submission(), mode: .copy, format: .png,
            name: "Prepared result / 待核对成果", at: .now)
        prepared = try await publication.prepare(operation, rendered: output)
        try images.listSaved(); await images.work?.value
        try images.listDrafts(); await images.work?.value
    }
    func close() { workspace.cancelSearchBeforeStoreClose(); fixture.close() }
}

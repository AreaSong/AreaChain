import AppKit
import ApplicationCore
import CoreContracts
import Domain
import LocalData
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreOCRNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func realResultsAndDurableBindingRecoveryRenderInsideTheExistingResourcePreview(language: String, scheme: ColorScheme) async throws {
        let data = try await CoreOCRNativeData(restored: true, withBinding: true); defer { data.close() }
        data.workspace.updateSearchLocale(language)
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: data.fixture.task, language: language, scheme: scheme, size: size, workspace: data.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("ocr-result-binding-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("ocr-result-binding-zh-dark-minimum") }
            let axes = SettingsButtonTestSupport.elements(host.window.contentView).map { node in
                ["accessibilityIdentifier", "accessibilityRole", "accessibilityLabel"].map {
                    SettingsButtonTestSupport.value(node, $0) as? String ?? ""
                }.joined(separator: " | ")
            }.joined(separator: "\n")
            Attachment.record(Data(axes.utf8), named: "ocr-native-actual-ax.txt")
            let result = try host.strings(identifier: "ocr.results.panel")
            let output = try host.strings(identifier: "ocr.output.panel")
            #expect(result.contains(L10n.string("ocr.results", locale: host.locale)))
            #expect(output.contains(L10n.string("ocr.output.unverified", locale: host.locale)))
            #expect(output.contains(L10n.string("ocr.action.output-resolve", locale: host.locale)))
            #expect(output.contains(L10n.string("ocr.action.output-retry", locale: host.locale)))
            let binding = try #require(data.ocr.activeJob?.bindings.first)
            #expect(output.contains(binding.request.reference.invocation.rawValue.uuidString))
            #expect(output.contains(binding.request.reference.request.rawValue.uuidString))
            #expect(output.contains(binding.sourceRevision.rawValue.uuidString))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                                "syntax.workspace.actions.bounds"], in: host.window)
            #expect(host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (scheme == .dark ? .darkAqua : .aqua))

        }
    }
}

@Suite(.serialized) @MainActor
struct CoreOCRNativeInputTests {
    @Test(arguments: ["en", "zh-Hans"])
    func originalPanelAppendsCorrectedTextToARepeatDefinitionByName(language: String) async throws {
        let data = try await CoreOCRNativeData(restored: false, withBinding: false, outputTasks: { $0 }); defer { data.close() }
        let job = try #require(data.ocr.activeJob)
        try data.ocr.draft(job: job.definition.reference, ordinal: 0).text = "Corrected in the existing panel"
        try data.ocr.saveCorrection(job: job.definition.reference, ordinal: 0)
        await data.ocr.work?.value
        let create = "/task create \"Repeat output\" --body Existing"
            + " --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(data.fixture.command(create))
        let host = try CoreTaskNativeHost(data: data.fixture.task, language: language, workspace: data.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.placeholderString == L10n.string("ocr.output.targetName", locale: host.locale) })
        try await SettingsButtonTestSupport.reveal(field, in: host.window)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(host.window.firstResponder as? NSTextView)
        editor.insertText("Repeat output", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        let button = try SettingsButtonTestSupport.button("ocr.action.append-task", locale: language, in: host.window)
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(button.responds(to: press))
        _ = button.perform(press)
        await data.ocr.work?.value
        let after = try data.fixture.task.store.readTaskDefinitionContent(.name("Repeat output"))
        #expect(after.document.blocks.first?.content == .paragraph("Existing"))
        #expect(after.document.blocks.contains { $0.content == .paragraph("Corrected in the existing panel") })
        #expect(after.document.relations.map(\.target) == job.pages.map { .fixed($0.input.source) })
    }

    @Test func correctionProtectsMarkedTextAndNativeUndoRedoBeforeAnExplicitSave() async throws {
        let data = try await CoreOCRNativeData(restored: false, withBinding: false); defer { data.close() }
        let job = try #require(data.ocr.activeJob)
        let draft = try data.ocr.draft(job: job.definition.reference, ordinal: 0)
        let host = try CoreTaskNativeHost(data: data.fixture.task, workspace: data.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let editor = try #require(host.editors.first { $0.string == draft.text })
        try await SettingsButtonTestSupport.reveal(editor, in: host.window)
        try #require(host.window.makeFirstResponder(editor))
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        let markedReturn = try host.returnEvent(command: true)
        #expect(host.window.performKeyEquivalent(with: markedReturn))
        #expect(editor.hasMarkedText() && data.ocr.work == nil && data.ocr.activeJob?.revision == job.revision)
        editor.unmarkText(); try await SystemPageHost.settle(host.window)
        let before = editor.string
        let undo = try #require(editor.undoManager); undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText(" human correction", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try await SystemPageHost.settle(host.window)
        #expect(draft.text == before + " human correction")
        undo.undo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == before && draft.text == before)
        undo.redo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == before + " human correction" && draft.text == editor.string)
        let saveReturn = try host.returnEvent(command: true)
        #expect(host.window.performKeyEquivalent(with: saveReturn))
        await data.ocr.work?.value
        #expect(data.ocr.activeJob?.pages[0].editedText == before + " human correction")
        let records = try data.fixture.task.store.listRecords(limit: 100, after: nil).items
        let tasks = try data.fixture.task.store.listTasks(limit: 100, after: nil).items
        #expect(records.isEmpty && tasks.isEmpty)
    }
}

@MainActor private final class CoreOCRNativeData {
    let fixture: CoreResourceWorkspaceFixture
    let workspace: CoreWorkspaceSession
    let ocr: CoreOCRSession
    init(restored: Bool, withBinding: Bool, outputTasks: ((TemporaryTaskStore) -> any TaskAggregatePersistencePort)? = nil) async throws {
        fixture = try CoreResourceWorkspaceFixture(ocr: true, outputTasks: outputTasks)
        let original = try #require(fixture.ocr)
        let source = try await fixture.importFile(try fixture.file("native-ocr.png", CoreOCRAdapterFixture.png(
            CoreOCRAdapterFixture.image(["NATIVE OCR RESULT", "原生识别文本"]))), name: "Owned source / 自生成来源")
        try original.start(sources: [source.content.reference], configuration: CoreOCRAction.configuration())
        await original.work?.value; await fixture.workspace.resourcePreviewWork?.value
        #expect(original.activeJob?.isComplete == true)
        if withBinding {
            #expect(!fixture.workspace.invokeOCROutput(.newRecord, input: .init(title: "Saved native output")))
            await original.work?.value
        }
        if restored {
            let job = try #require(original.activeJob)
            ocr = CoreOCRSession(port: fixture.task.store, resources: fixture.task.store, library: fixture.task.library,
                commandBuffer: fixture.task.session.commandBuffer,
                outputs: CoreOCROutputs(tasks: fixture.task.store, records: fixture.task.store))
            workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
                navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources,
                resourceSourceReader: CoreResourceSourceReader(root: fixture.sourceRoot), ocr: ocr)
            try ocr.open(job.definition.reference); await ocr.work?.value
            workspace.startResourcePreview(.fixed(source.content.reference)); await workspace.resourcePreviewWork?.value
        } else { ocr = original; workspace = fixture.workspace }
    }
    func close() { workspace.cancelSearchBeforeStoreClose(); fixture.close() }
}

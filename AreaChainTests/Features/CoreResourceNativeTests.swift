import AppKit
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreResourceNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func resourcePageAndManagedPreviewFitExistingWorkspaceAcrossLanguagesAndSizes(language: String, scheme: ColorScheme) async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let saved = try await f.importFile(try f.file("own.png", f.image()), name: "Owned image / 自生成图片", notes: "Resource notes / 资源备注")
        #expect(f.resources.open(saved.metadata.reference.object))
        f.workspace.navigation.selectedTab = .attachments
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            #expect(try host.strings(identifier: "workspace.header.title").contains(L10n.string("resources.title", locale: host.locale)))
            #expect(host.fields.contains { $0.stringValue == saved.metadata.name })
            #expect(host.editors.contains { $0.string == saved.metadata.notes })
            let buttons = try host.strings(role: "AXButton")
            #expect(buttons.contains(L10n.string("core.tasks.save", locale: host.locale)))
            #expect(buttons.contains(L10n.string("resources.action.source", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                                "syntax.workspace.actions.bounds"], in: host.window)
            #expect(host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (scheme == .dark ? .darkAqua : .aqua))
            _ = f.workspace.invokeResource(.open, input: .init(target: saved.metadata.reference.object))
            await f.workspace.resourcePreviewWork?.value
            try await SystemPageHost.settle(host.window)
            guard case .image = f.workspace.resourcePreview?.visual else { Issue.record("real PNG not decoded"); return }
            #expect(try host.strings(role: "AXButton").contains(L10n.string("content.preview.close", locale: host.locale)))
            if language == "en", scheme == .light, !minimum { try host.attachPNG("core-resource-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("core-resource-zh-dark-minimum") }
            f.workspace.invokePreviewClose()
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreResourceNativeInputTests {
    @Test func resourceNotesKeepMarkedTextAndUndoThenSaveThroughTheRegisteredAction() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let source = try f.file("notes.txt", Data("own file".utf8))
        _ = f.workspace.invokeResource(.source, input: .init(fields: ["source": source.path]))
        f.resources.creator.name = "Native resource"
        f.resources.creator.notes = "before"
        let host = try CoreTaskNativeHost(data: f.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let editor = try #require(host.editors.first { $0.string == "before" })
        try #require(host.window.makeFirstResponder(editor))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        #expect(host.window.performKeyEquivalent(with: try host.returnEvent(command: true)))
        #expect(editor.hasMarkedText() && f.workspace.resourceWork == nil && f.resources.items.isEmpty)
        editor.unmarkText()
        try await SystemPageHost.settle(host.window)
        let baseline = editor.string
        let undo = try #require(editor.undoManager)
        undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.setSelectedRange(.init(location: (baseline as NSString).length, length: 0))
        editor.insertText(" appended", replacementRange: .init(location: NSNotFound, length: 0))
        try await SystemPageHost.settle(host.window)
        #expect(f.resources.creator.notes == baseline + " appended")
        undo.undo()
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == baseline && f.resources.creator.notes == baseline)
        undo.redo()
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == baseline + " appended" && f.resources.creator.notes == editor.string)
        #expect(host.window.performKeyEquivalent(with: try host.returnEvent(command: true)))
        await f.workspace.resourceWork?.value
        #expect(try f.resources.readTarget(.name("Native resource")).metadata.notes == baseline + " appended")
    }
}

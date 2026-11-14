import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSearchNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func realWorkspaceShowsLibraryResultsAndMetadataOnlyPreview(language: String, scheme: ColorScheme) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedRecord("needle record", body: "Own needle paragraph", table: "Own needle cell")
        let object = ObjectRef(library: f.task.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "needle no body", kind: .oneTime)
        try f.task.store.createTask(definition, occurrence: TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh()))
        f.workspace.navigation.selectedTab = .diary
        f.task.session.commandDraft = "needle"
        try await f.settle()
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }
            try await f.settle(); try await SystemPageHost.settle(host.window)
            #expect(f.search.items.count == 2)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("core-search-observed-layout") }
            let title = try host.strings(identifier: "workspace.header.title")
            #expect(title.contains(L10n.string("workspace.search.title", locale: host.locale)))
            #expect(host.fields.contains { $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale) })
            #expect(try host.strings(identifier: "content.search.feedback").contains(L10n.string("content.search.results", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                               "syntax.workspace.actions.bounds", "content.search.feedback"], in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("core-search-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("core-search-zh-dark-minimum") }
            await f.search.open(object, location: .title, from: f.search.source)?.value
            try await SystemPageHost.settle(host.window)
            #expect(f.workspace.preview == nil && f.workspace.metadataPreview?.object.object == object)
            #expect(!NativeSyntaxUI.identifiers(in: host.window).contains("content.structured.editor"))
            #expect(try host.strings(identifier: "content.search.noBody").contains(L10n.string("content.search.noBody", locale: host.locale)))
            f.workspace.invokePreviewClose()
            try await SystemPageHost.settle(host.window)
            #expect(!f.workspace.hasPreview && f.search.isPresented)
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreSearchNativeInputTests {
    @Test func nativeHeaderCompositionDoesNotExecuteCommandsAndOrdinaryTextThenUsesTheSameCommandChain() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("needle task")
        _ = try f.seedRecord("needle record", body: "record body")
        let host = try CoreTaskNativeHost(data: f.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale)
        })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("/task create Unwanted", selectedRange: .init(location: 21, length: 0),
            replacementRange: .init(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        #expect(try f.task.store.listTasks(limit: 100).items.count == 1)
        editor.unmarkText()
        editor.insertText("needle", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await f.settle(); try await SystemPageHost.settle(host.window)
        #expect(f.search.items.count == 2 && f.task.session.commandDraft == "needle")
        #expect(host.window.firstResponder === editor)
        editor.insertText("/record create \"Native command body\" --title \"Native search record\"",
            replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        #expect(try f.task.store.readRecordTarget(.name("Native search record")).metadata.title == "Native search record")
        #expect(try f.task.store.listRecords(limit: 100).items.count == 2)
        #expect(f.task.session.commandDraft.isEmpty)
        #expect(f.port.mainThreadReads == 0)
    }
}

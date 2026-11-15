import AppKit
import ApplicationCore
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreClipboardOriginalNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func originalFormatControlsAndArchiveMappingsUseTheSameClipboardPage(language: String, scheme: ColorScheme) async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        try f.clipboard.observeOriginal(.html, sample: true)
        let html = try #require(f.clipboard.observations.first)
        try f.clipboard.retainOriginal(html.id, name: "HTML Original / 原件"); await f.clipboard.work?.value
        try f.clipboard.observeOriginal(.rtf, sample: false)
        let rtf = try #require(f.clipboard.observations.first)
        try f.clipboard.retainOriginal(rtf.id, name: "RTF Original / 原件"); await f.clipboard.work?.value
        for minimum in [false, true] {
            let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme,
                size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, workspace: f.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let strings = try host.strings(identifier: "clipboard.retention.panel")
            #expect(strings.contains("clipboard.html") && strings.contains("clipboard.rtf"))
            #expect(strings.contains(L10n.string("clipboard.original.scope", locale: host.locale)))
            #expect(strings.contains(L10n.string("clipboard.original.archived", locale: host.locale)))
            let buttons = try host.strings(role: "AXButton")
            for key in ["clipboard.original.observe-original.html", "clipboard.original.observe-original.rtf",
                        "clipboard.retention.action.retain-original"] {
                #expect(buttons.contains(L10n.string(String.LocalizationValue(key), locale: host.locale)))
            }
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds"], in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("clipboard-original-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("clipboard-original-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreClipboardOriginalNativeInputTests {
    @Test func explicitHTMLAndRTFButtonsArchiveTheChosenOriginalAndNeverCreateConvertedRecords() async throws {
        let f = try CoreClipboardFixture(); defer { f.close() }
        f.clipboard.name = "Native HTML archive"
        let host = try CoreTaskNativeHost(data: f.base.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window); try await SystemPageHost.settle(host.window)
        try await click("clipboard.sample-original.html", host)
        try await SystemPageHost.settle(host.window)
        let html = try #require(f.clipboard.observations.first)
        #expect(html.observation.representation == "public.html")
        try await click("clipboard.retain-original", host); await f.clipboard.work?.value
        let keptHTML = try f.base.resources.readTarget(.name("Native HTML archive"))
        #expect(try f.base.task.store.openResource(.fixed(keptHTML.content.reference)).bytes == html.bytes)
        try await click("clipboard.clear", host); try await SystemPageHost.settle(host.window)
        try await click("clipboard.observe-original.rtf", host); try await SystemPageHost.settle(host.window)
        let rtf = try #require(f.clipboard.observations.first)
        let expectedRTF = try CoreClipboardObservationReader.sampleBytes(.rtf)
        #expect(rtf.observation.representation == "public.rtf" && rtf.bytes == expectedRTF)
        let field = try #require(host.fields.first { $0.stringValue == "Native HTML archive" })
        try await SettingsButtonTestSupport.reveal(field, in: host.window); try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil); editor.insertText("Native RTF archive", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        try await click("clipboard.retain-original", host); await f.clipboard.work?.value
        let keptRTF = try f.base.resources.readTarget(.name("Native RTF archive"))
        #expect(try f.base.task.store.openResource(.fixed(keptRTF.content.reference)).bytes == rtf.bytes)
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 2)
        #expect(try f.base.task.store.listRecords(limit: 10, after: nil).items.isEmpty)
        #expect(f.clipboard.canClose)
    }
    private func click(_ identifier: String, _ host: CoreTaskNativeHost) async throws {
        let button = try SettingsButtonTestSupport.button(identifier, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
    }
}

import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardCollectNativeTests {
    @Test func inlineButtonBuildsAndOpensTheExistingCollectionPage() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let first = try f.base.file("Z first.txt", Data([8])), second = try f.base.file("A second.txt", Data([8]))
        try await f.observe([first, second])
        let host = try CoreTaskNativeHost(data: f.base.task, language: "en", workspace: f.workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(SettingsButtonTestSupport.elements(host.window.contentView)
            .compactMap { $0 as? DaybookAppKitTextField }.first { $0.placeholderString == "Collection name" })
        try await SettingsButtonTestSupport.reveal(field, in: host.window)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(host.window.firstResponder as? NSTextView)
        editor.insertText("Native files", replacementRange: .init(location: 0, length: 0))
        let observation = try #require(f.files.observations.first?.input.observation)
        #expect(f.files.collectionDraft(observation).title == "Native files")
        try await click("clipboard.import-and-collect", in: host.window)
        await f.files.work?.value
        #expect(f.files.rows.first?.collection?.current.title == "Native files")
        #expect(f.files.collectionDraft(observation).title.isEmpty)
        try await click("clipboard.file-open-collection", in: host.window)
        await f.workspace.collections?.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.navigation.selectedTab == .collections)
        let text = try host.strings(identifier: "collections.page")
        #expect(text.contains("Native files") && text.contains("Z first.txt") && text.contains("A second.txt"))
    }

    @Test(.tags(.backgroundWindow)) func compactChineseDraftRemainsAfterLeavingTheClipboardPage() async throws {
        let f = try FilesSessionFixture(collections: true); defer { f.close() }
        let file = try f.base.file("中文文件.txt", Data([4])); try await f.observe([file])
        let ref = try #require(f.files.observations.first?.input.observation)
        let host = try CoreTaskNativeHost(data: f.base.task, language: "zh-Hans", scheme: .dark,
            size: DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        try await SystemPageHost.settle(host.window)
        f.files.editCollectionDraft(ref, title: "未提交集合", mode: .fixed)
        f.workspace.navigation.selectedTab = .allItems
        try await SystemPageHost.settle(host.window)
        f.workspace.navigation.selectedTab = .clipboard
        try await SystemPageHost.settle(host.window)
        let field = try #require(SettingsButtonTestSupport.elements(host.window.contentView)
            .compactMap { $0 as? DaybookAppKitTextField }.first { $0.placeholderString == "集合名称" })
        #expect(field.stringValue == "未提交集合" && f.files.collectionDraft(ref).mode == .fixed)
        let text = try host.strings(identifier: "clipboard.files.panel")
        #expect(text.contains("导入并建集合") && text.contains("固定导入版本"))
        #expect(f.files.pending.isEmpty)
    }

    private func click(_ id: String, in window: NSWindow) async throws {
        let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        })
        try await SettingsButtonTestSupport.reveal(node, in: window)
        try await SettingsButtonTestSupport.click(node, in: window)
    }
}

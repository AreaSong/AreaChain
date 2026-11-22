import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreBookmarkOfflineNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func offlineReaderShowsFixedImageAndOmissionAndReturnsToTheBookmark(language: String) async throws {
        let f = try BookmarkOfflineFixture()
        defer { try? f.store.close() }
        try f.create()
        try await f.fetch()
        let archived = try f.archive()
        let source = try #require(archived.versions.first)
        let small = language == "zh-Hans"
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OfflineNative." + UUID().uuidString)))
        let root = MainSplitWorkspaceView(isolatedCore: f.workspace.navigation, workspace: f.workspace)
        let window = SystemPageHost.window(root, container: try AppStartup.memoryContainer(),
            scheme: small ? .dark : .light, locale: language,
            size: small ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try await click("bookmarks.offline.version", window: window)
        #expect(archived.reader?.snapshot.version == source.version)
        for _ in 0..<30 where !NativeSyntaxUI.identifiers(in: window).contains("bookmarks.offline.fixedImage") {
            try await SystemPageHost.settle(window)
        }
        let identifiers = NativeSyntaxUI.identifiers(in: window)
        #expect(identifiers.contains("bookmarks.offline.reader"))
        #expect(identifiers.contains("bookmarks.offline.fixedImage") && identifiers.contains("bookmarks.offline.omittedImage"))
        try OverlaySurfaceTestSupport.record(window, name: "bookmark-offline-" + language)
        try await click("bookmarks.offline.openImage", window: window)
        await f.workspace.resourcePreviewWork?.value
        #expect(f.workspace.resourcePreview?.reference == source.document.relations.first?.target)
        try #require(f.command("/content close"))
        try await SystemPageHost.settle(window)
        #expect(archived.reader?.snapshot.version == source.version)
        try await click("bookmark.snapshot-close", window: window)
        #expect(archived.reader == nil)
        #expect(f.workspace.bookmarks?.activeDraft?.baseline?.title == "Archive")
    }

    @Test func originalPageStopsThenRetriesPreparedContentAndResolvesTheLostReceipt() async throws {
        let f = try BookmarkOfflineFixture(), gate = OfflinePreparationGate()
        defer { gate.release(); try? f.store.close() }
        try f.create()
        let archive = CoreBookmarkArchiveSession(port: OfflineFaultPort(f.store, prepared: { try gate.pause() }),
            resources: f.store, client: f.client, buffer: f.workspace.tasks.commandBuffer)
        f.workspace.bookmarks?.archive = archive
        #expect(!f.command("/bookmark fetch Archive"))
        let original = try #require(archive.stoppable)
        for _ in 0..<300 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        try #require(gate.entered)
        try #require(f.command("/bookmark discard"))
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OfflineStop." + UUID().uuidString)))
        let window = SystemPageHost.window(MainSplitWorkspaceView(isolatedCore: f.workspace.navigation, workspace: f.workspace),
            container: try AppStartup.memoryContainer(), scheme: .light, locale: "en", size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try await click("bookmark.snapshot-stop", window: window)
        gate.release()
        await archive.work?.value
        #expect(archive.stoppable == nil && archive.pending == [original] && archive.messageKey == "bookmarks.offline.stopped")
        let before = await f.transfers.requests
        try #require(f.command("/bookmark open Archive"))
        try await SystemPageHost.settle(window)
        try await click("bookmark.snapshot-retry", window: window)
        await archive.work?.value
        #expect(archive.hasUnconfirmed && archive.pending == [original] && archive.versions.count == 1)
        try await SystemPageHost.settle(window)
        try await click("bookmark.snapshot-resolve", window: window)
        await archive.work?.value
        let after = await f.transfers.requests
        #expect(!archive.hasUnconfirmed && archive.pending.isEmpty && after == before)
    }

    private func click(_ id: String, window: NSWindow) async throws {
        let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        }, Comment(rawValue: id + " — " + NativeSyntaxUI.identifiers(in: window).sorted().joined(separator: ", ")))
        try await SettingsButtonTestSupport.reveal(node, in: window)
        try await SettingsButtonTestSupport.click(node, in: window)
        try await SystemPageHost.settle(window)
    }
}

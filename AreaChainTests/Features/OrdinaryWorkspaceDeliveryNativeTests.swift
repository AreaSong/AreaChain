import AppKit
import ApplicationCore
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceDeliveryNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func originalPreviewEditorAndSavedTableDeliverThroughTheSameNativeWorkbench(language: String) async throws {
        let f = try OrdinaryWorkspaceDeliveryFixture()
        defer { f.close() }
        let defaults = try #require(UserDefaults(suiteName: "AreaChain.OrdinaryDeliveryNative." + UUID().uuidString))
        let preferences = AppPreferences(defaults: defaults)
        preferences.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try f.base.candidate(preferences: preferences, registry: registry, deliveryTargets: f.targets)
        let activation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.session.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(activation)
        }
        f.base.delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let workspace = try await f.base.open(host, create: true)
        let source = try await f.base.retainOCRImage(in: workspace)
        let delivery = try #require(workspace.resourceDelivery)
        workspace.startResourcePreview(.fixed(source.version))
        await workspace.resourcePreviewWork?.value
        try await press("image.delivery.copyOriginal", in: window)
        await delivery.work?.value
        #expect(delivery.items.last?.status == .delivered)
        #expect(f.board.pasteboardItems?.first?.data(forType: .png) == source.bytes)
        try await f.openAndCrop(source.version, in: workspace)
        let draft = try #require(workspace.imageEdits?.activeDraft)
        draft.setField(.copyName, "native-crop.png")
        try await press("image.delivery.exportResult", in: window)
        await delivery.work?.value
        try f.verifyPixels("native-crop.png", width: 1400, height: 800, media: delivery.items.last?.mediaType)
        #expect(delivery.items.last?.status == .delivered)
        await workspace.imageEdits?.activeDraftPersistenceWork?.value
        try await exportSavedRecordTable(f, workspace: workspace, window: window, delivery: delivery)
        #expect(delivery.items.count == 3)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
    }

    private func exportSavedRecordTable(
        _ fixture: OrdinaryWorkspaceDeliveryFixture, workspace: CoreWorkspaceSession,
        window: NSWindow, delivery: CoreResourceDeliverySession
    ) async throws {
        let saved = try fixture.saveTable(owner: "record", in: workspace)
        try #require(workspace.invokeRecord(.open, input: .init(target: saved.owner.object)))
        try await press("content.table.csv.exportSaved", in: window)
        await delivery.work?.value
        let item = try #require(delivery.items.last)
        #expect(item.tableSource?.version == saved.version && item.status == .delivered)
        guard case .file(let name) = item.target else { throw CoreResourceDeliveryFailure.invalidInput }
        let bytes = try fixture.bytes(name)
        #expect(try DocumentTableCSV.decode(bytes) == fixture.rows)
    }

    private func press(_ id: String, in window: NSWindow) async throws {
        try await SystemPageHost.settle(window)
        let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        })
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(node.responds(to: press))
        _ = node.perform(press)
        try await SystemPageHost.settle(window)
    }
}

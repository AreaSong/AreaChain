import LocalData
import SwiftData
import SwiftUI

/// 既有工作台窗口和单槽会话由同一宿主持有。打开窗口只挂载内容。
@MainActor final class OrdinaryLibraryWorkspaceHost {
    let session: OrdinaryLibraryWorkspaceSession
    let window: PanelWindowController

    init(
        slot: OrdinaryLocalLibrary.Slot, preferences: AppPreferences, registry: WindowRegistry,
        clipboardSource: OrdinaryClipboardSource? = nil, clipboardFilesSource: OrdinaryClipboardFilesSource? = nil,
        ocrOutput: CoreResourceDeliveryPasteboard? = nil,
        deliveryTargets: OrdinaryDeliveryTargets? = nil, bookmarkSource: OrdinaryBookmarkSource? = nil,
        captureSource: OrdinarySyntheticCaptureSource? = nil
    ) throws {
        guard preferences.ordinaryWindowSuite != nil else { throw AppLaunchPolicy.Rejection.testRuntime }
        if let ocrOutput, ocrOutput.name == clipboardSource?.reader.name { throw CoreResourceDeliveryFailure.invalidInput }
        if let output = deliveryTargets?.pasteboard.name, output == clipboardSource?.reader.name || output == ocrOutput?.name {
            throw CoreResourceDeliveryFailure.invalidInput
        }
        if let files = clipboardFilesSource?.boardName,
           files == clipboardSource?.reader.name || files == ocrOutput?.name || files == deliveryTargets?.pasteboard.name {
            throw CoreClipboardFailure.invalidTarget
        }
        let session = OrdinaryLibraryWorkspaceSession(slot: slot, clipboardSource: clipboardSource,
            clipboardFilesSource: clipboardFilesSource, ocrOutput: ocrOutput,
            deliveryTargets: deliveryTargets, bookmarkSource: bookmarkSource, preferences: preferences, captureSource: captureSource)
        let container = try AppStartup.memoryContainer()
        let window = PanelWindowController(titleKey: "window.workspace", size: DaybookMetrics.Window.workspaceSize,
            minSize: DaybookMetrics.Window.workspaceMinSize, preferences: preferences, registry: registry, windowClosed: { _ in }) {
            AnyView(OrdinaryLibraryWorkspaceRoot(session: session).appChrome(prefs: preferences).modelContainer(container))
        }
        self.session = session
        self.window = window
        window.installOrdinaryCloseSession(session)
        session.workspaceDidChange = { [weak window, weak session] in
            if let session { window?.ordinaryWorkspaceDidChange(session) }
        }
    }

    func show() {
        AppWindows.revealWorkspace(opening: .init(navigation: session.navigation, dismissOverlay: {},
            activate: AppWindows.becomeActive, show: window.show))
    }

    func prepareToTerminate() -> Bool { session.prepareToTerminate() }
}

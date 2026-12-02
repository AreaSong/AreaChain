import AppKit
import CoreContracts
import LocalData
import SwiftData
import SwiftUI

enum OrdinaryWorkspaceLaunchFailure: Error, Equatable { case preferences, source, developmentSourceUnavailable }

/// 既有工作台窗口和单槽会话由同一宿主持有。打开窗口只挂载内容。
@MainActor final class OrdinaryLibraryWorkspaceHost {
    let session: OrdinaryLibraryWorkspaceSession
    let window: PanelWindowController

    static func application() throws -> OrdinaryLibraryWorkspaceHost {
        try AppStartup.requireOrdinaryApplicationSource()
        return try assemble(slot: { try OrdinaryLocalLibrary.managedCandidate(library: .fresh()).singleSlot },
            preferences: AppPreferences.ordinaryApplicationWindow, registry: WindowRegistry(), diagnosticOutput: .application)
    }

    static func assemble(slot: () throws -> OrdinaryLocalLibrary.Slot, preferences: () throws -> AppPreferences,
                         registry: WindowRegistry, diagnosticOutput: ProjectDiagnostics.Output? = nil) throws -> OrdinaryLibraryWorkspaceHost {
        try OrdinaryLibraryWorkspaceHost(slot: slot(), preferences: preferences(), registry: registry, diagnosticOutput: diagnosticOutput)
    }

    init(
        slot: OrdinaryLocalLibrary.Slot, preferences: AppPreferences, registry: WindowRegistry,
        clipboardSource: OrdinaryClipboardSource? = nil, clipboardFilesSource: OrdinaryClipboardFilesSource? = nil,
        ocrOutput: CoreResourceDeliveryPasteboard? = nil,
        deliveryTargets: OrdinaryDeliveryTargets? = nil, bookmarkSource: OrdinaryBookmarkSource? = nil,
        captureSource: OrdinarySyntheticCaptureSource? = nil, diagnosticOutput: ProjectDiagnostics.Output? = nil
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
            deliveryTargets: deliveryTargets, bookmarkSource: bookmarkSource, preferences: preferences, captureSource: captureSource,
            diagnosticOutput: diagnosticOutput)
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

    func show() { AppWindows.revealWorkspace(opening: windowOpening) }

    func showSettings() {
        show()
        guard let action = session.registry.action(for: CoreTabAction.actionID) as? CoreTabAction,
              let source = action.capture(requiresKey: false) else { return }
        let result = action.invoke(.settings, source: source, requiresKey: false)
        if !result.success { session.workspace?.tasks.reportFeedback(result) }
    }

    @discardableResult func focusSearch() -> Bool {
        if let active = NSApp.keyWindow, active !== window.hostedWindow { return false }
        let opening = !window.isOpen
        if opening { show() }
        guard let panel = window.hostedWindow as? WorkspacePanelWindow, let action = panel.coreSearchFocusAction else { return false }
        panel.contentView?.layoutSubtreeIfNeeded()
        let focused = action.invoke().success
        // AppKit 重显窗口后的布局可能恢复先前的首响应者。重用原窗口的有界焦点票。
        if opening { action.deferAfterOpening(panel, navigation: session.navigation, retainMountedFocus: focused) }
        return focused
    }

    private var windowOpening: AppWindows.WorkspaceOpening {
        .init(navigation: session.navigation, dismissOverlay: {}, activate: AppWindows.becomeActive, show: window.show)
    }

    func reportUnavailableEntry() { session.reportUnavailableEntry() }

    func prepareToTerminate() -> Bool { session.prepareToTerminate() }
}

/// 确认后到 AppKit 执行退出之间，后来的输入必须获得自己的退出决策。
@MainActor final class OrdinaryWorkspaceQuitTicket {
    private let host: OrdinaryLibraryWorkspaceHost
    private let session: OrdinaryLibraryWorkspaceSession
    private let buffer: CoreCommandBuffer
    private let input: CoreCommandSubmission

    init(_ host: OrdinaryLibraryWorkspaceHost) {
        self.host = host
        session = host.session
        buffer = host.session.commandBuffer
        input = buffer.capture(buffer.text)
    }

    func matches(_ current: OrdinaryLibraryWorkspaceHost) -> Bool {
        current === host && current.session === session && current.session.commandBuffer === buffer && buffer.matches(input)
    }
}

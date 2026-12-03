import AppKit
import LocalData
import Observation
import SwiftUI

@main
enum AreaChainEntry {
    @MainActor static func main() {
        AppStartup.requireAllowed()
        if AppStartup.policy == .interactiveQA, CommandLine.arguments.contains("--qa-create-session") {
            guard case .success(let descriptor) = AppStartup.interactiveSession else { exit(78) }
            print(descriptor.root.appendingPathComponent("session.json").path)
            exit(0)
        }
        AreaChainApp.main()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    var terminationPolicy = AppStartup.requireAllowed()
    private var interactiveQA: InteractiveQAWorkspace?
    private var ordinaryApplicationMenu: OrdinaryApplicationMenu?
    @Published private var ordinaryWorkspace: OrdinaryLibraryWorkspaceHost? {
        didSet { observeOrdinaryMenuBindings() }
    }
    var terminationLocale: () -> Locale = { AppLanguage.system.resolvedLocale }
    @Published private var startupFailure: OrdinaryWorkspaceLaunchFailure?
    private var hasPendingUnsupportedEntry = false
    private var isConfirmingTermination = false
    private var confirmedQuit: OrdinaryWorkspaceQuitTicket?
    var scheduleTermination: (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
        DispatchQueue.main.async(execute: work)
    }
    var invokeTermination: () -> Void = { NSApp.terminate(nil) }
    var presentQuitConfirmation: (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
    var prepareWorkspaceTermination: () -> Bool = { true }

    func installOrdinaryWorkspaceCandidate(
        slot: OrdinaryLocalLibrary.Slot, preferences: AppPreferences, registry: WindowRegistry,
        clipboardSource: OrdinaryClipboardSource? = nil, clipboardFilesSource: OrdinaryClipboardFilesSource? = nil,
        ocrOutput: CoreResourceDeliveryPasteboard? = nil,
        deliveryTargets: OrdinaryDeliveryTargets? = nil, bookmarkSource: OrdinaryBookmarkSource? = nil,
        captureSource: OrdinarySyntheticCaptureSource? = nil
    ) throws -> OrdinaryLibraryWorkspaceHost {
        guard AppStartup.requireAllowed() == .testing, ordinaryWorkspace == nil else { throw AppLaunchPolicy.Rejection.testRuntime }
        let candidate = try OrdinaryLibraryWorkspaceHost(slot: slot, preferences: preferences, registry: registry,
            clipboardSource: clipboardSource, clipboardFilesSource: clipboardFilesSource, ocrOutput: ocrOutput,
            deliveryTargets: deliveryTargets, bookmarkSource: bookmarkSource, captureSource: captureSource)
        try installOrdinaryWorkspaceFixture(candidate)
        return candidate
    }

    func installOrdinaryWorkspaceFixture(_ candidate: OrdinaryLibraryWorkspaceHost) throws {
        guard AppStartup.requireAllowed() == .testing, ordinaryWorkspace == nil else { throw AppLaunchPolicy.Rejection.testRuntime }
        ordinaryWorkspace = candidate
        if hasPendingUnsupportedEntry { candidate.reportUnavailableEntry(); hasPendingUnsupportedEntry = false }
    }

    func ownsOrdinaryWorkspace(_ host: OrdinaryLibraryWorkspaceHost) -> Bool { ordinaryWorkspace === host }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try AppStartup.requireAllowed().construct(application: startApplicationServices, testing: {
                self.ordinaryWorkspace?.show()
            }, interactiveQA: {
                let workspace = try InteractiveQAWorkspace(descriptor: AppStartup.interactiveSession.get())
                self.interactiveQA = workspace
                workspace.show()
            })
        } catch {
            fputs("AreaChain QA session unavailable [78]\n", stderr)
            exit(78)
        }
    }

    private func startApplicationServices() {
        guard ordinaryWorkspace == nil, startupFailure == nil else { return }
        do {
            let host = try OrdinaryLibraryWorkspaceHost.application()
            ordinaryWorkspace = host
            installOrdinaryApplicationQuit()
            if hasPendingUnsupportedEntry || CommandLine.arguments.contains("--open-workspace-shell-preview") {
                host.reportUnavailableEntry()
            }
            hasPendingUnsupportedEntry = false
            terminationLocale = { [weak host] in host?.session.preferences?.resolvedLocale ?? AppLanguage.system.resolvedLocale }
            host.show()
            if !mountOrdinaryApplicationMenu() {
                DispatchQueue.main.async { [weak self] in _ = self?.mountOrdinaryApplicationMenu() }
            }
        } catch {
            startupFailure = (error as? OrdinaryWorkspaceLaunchFailure) ?? .source
            showOrdinaryWorkspace()
        }
    }

    func showOrdinaryWorkspace(settings: Bool = false) {
        if let ordinaryWorkspace {
            if settings { ordinaryWorkspace.showSettings() } else { ordinaryWorkspace.show() }
        } else if let startupFailure {
            let locale = terminationLocale()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.string("workspace.start.unavailable", locale: locale)
            let explanation: String.LocalizationValue = switch startupFailure {
            case .preferences: "workspace.start.preferencesUnavailable"
            case .source: "workspace.start.sourceUnavailable"
            case .developmentSourceUnavailable: "workspace.start.developmentSourceUnavailable"
            }
            alert.informativeText = L10n.string(explanation, locale: locale)
            AppWindows.becomeActive()
            _ = alert.runModal()
        }
    }

    @objc func focusOrdinaryWorkspaceSearch(_ sender: Any?) {
        guard acceptsOrdinaryMenuSender(sender, role: .search) else { return }
        if let ordinaryWorkspace { _ = ordinaryWorkspace.focusSearch() }
        else { showOrdinaryWorkspace() }
    }

    @objc func openOrdinaryWorkspaceFromMenu(_ sender: Any?) {
        guard acceptsOrdinaryMenuSender(sender, role: .workspace) else { return }
        showOrdinaryWorkspace()
    }

    @objc func openOrdinarySettingsFromMenu(_ sender: Any?) {
        guard acceptsOrdinaryMenuSender(sender, role: .settings) else { return }
        showOrdinaryWorkspace(settings: true)
    }

    @objc func quitFromOrdinaryMenu(_ sender: Any?) {
        guard acceptsOrdinaryMenuSender(sender, role: .quit) else { return }
        invokeTermination()
    }

    private func acceptsOrdinaryMenuSender(_ sender: Any?, role: OrdinaryWorkspaceMenuItem) -> Bool {
        guard let item = sender as? NSMenuItem else { return true }
        if item.identifier == role.nativeIdentifier { return ordinaryApplicationMenu?.accepts(item, role: role) == true }
        return item.keyEquivalent.isEmpty
    }

    @discardableResult func mountOrdinaryApplicationMenu() -> Bool {
        guard ordinaryWorkspace != nil, let menu = NSApp.mainMenu else { return false }
        if let ordinaryApplicationMenu {
            guard ordinaryApplicationMenu.main === menu else { return false }
        } else {
            ordinaryApplicationMenu = OrdinaryApplicationMenu(main: menu, owner: self)
        }
        ordinaryApplicationMenu?.refresh()
        return ordinaryApplicationMenu != nil
    }

    func unmountOrdinaryApplicationMenu() {
        ordinaryApplicationMenu?.detach()
        ordinaryApplicationMenu = nil
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if terminationPolicy == .application { mountOrdinaryApplicationMenu() }
    }

    var canOpenOrdinaryMenuDestination: Bool { ordinaryWorkspace != nil || startupFailure != nil }

    var ordinaryMenuLocale: Locale {
        ordinaryWorkspace?.session.preferences?.resolvedLocale ?? AppLanguage.system.resolvedLocale
    }

    var ordinarySearchMenuLabel: String {
        let locale = ordinaryMenuLocale
        let title = L10n.string("shortcut.search", locale: locale)
        guard let chord = ordinaryWorkspace?.session.preferences?.ordinarySearchShortcut?.chord else { return title }
        return title + " (" + chord.displayName(locale: locale) + ")"
    }

    var ordinarySearchMenuBinding: OrdinarySearchShortcut? { ordinaryWorkspace?.session.preferences?.ordinarySearchShortcut }

    func ordinaryMenuBinding(for item: OrdinaryWorkspaceMenuItem) -> OrdinarySearchShortcut? {
        guard let action = item.shortcutAction else { return nil }
        return ordinaryWorkspace?.session.preferences?.ordinaryShortcuts?[action]
    }

    private func observeOrdinaryMenuBindings() {
        let host = ordinaryWorkspace
        withObservationTracking {
            _ = ordinarySearchMenuLabel
            for item in OrdinaryWorkspaceMenuItem.allCases {
                _ = ordinaryMenuBinding(for: item)?.published
                _ = ordinaryMenuBinding(for: item)?.chord
            }
        } onChange: { [weak self, weak host] in
            Task { @MainActor in
                guard let self, let host, self.ordinaryWorkspace === host else { return }
                self.ordinaryApplicationMenu?.refresh()
                self.objectWillChange.send()
                self.observeOrdinaryMenuBindings()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard AppStartup.requireAllowed() == .application else { return }
        receiveOrdinaryWorkspaceURLs(urls)
    }

    func receiveOrdinaryWorkspaceURLs(_ urls: [URL]) {
        let local = urls.filter { $0.scheme == "areachain" }
        guard !local.isEmpty else { return }
        let unsupported = local.contains { !Self.isWorkbenchURL($0) }
        if let ordinaryWorkspace {
            if unsupported { ordinaryWorkspace.reportUnavailableEntry() }
            ordinaryWorkspace.show()
        } else if startupFailure != nil {
            showOrdinaryWorkspace()
        } else {
            hasPendingUnsupportedEntry = hasPendingUnsupportedEntry || unsupported
        }
    }

    static func isWorkbenchURL(_ url: URL) -> Bool {
        guard url.scheme == "areachain", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return false }
        return url.host == "workspace" && ["", "/"].contains(url.path)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let ordinaryWorkspace { ordinaryWorkspace.show(); return false }
        if terminationPolicy == .interactiveQA { interactiveQA?.show(); return false }
        if startupFailure != nil { showOrdinaryWorkspace(); return false }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let ordinaryWorkspace, terminationPolicy != .application {
            return ordinaryWorkspace.prepareToTerminate() ? .terminateNow : .terminateCancel
        }
        if terminationPolicy == .interactiveQA {
            do { try interactiveQA?.close(); return .terminateNow }
            catch { interactiveQA?.show(); return .terminateCancel }
        }
        guard terminationPolicy == .application else { return .terminateNow }
        if let confirmedQuit {
            self.confirmedQuit = nil
            guard let ordinaryWorkspace, confirmedQuit.matches(ordinaryWorkspace) else { return .terminateCancel }
            return ordinaryWorkspace.prepareToTerminate() ? .terminateNow : .terminateCancel
        }
        return confirmOrdinaryQuit(command: nil) ? .terminateNow : .terminateCancel
    }

    func installOrdinaryApplicationQuit() {
        ordinaryWorkspace?.session.installApplicationQuit { [weak self] in self?.confirmCommandQuit($0) ?? false }
    }

    private func confirmCommandQuit(_ command: CoreCommandSubmission) -> Bool {
        guard confirmedQuit == nil, let ordinaryWorkspace, confirmOrdinaryQuit(command: command) else { return false }
        let ticket = OrdinaryWorkspaceQuitTicket(ordinaryWorkspace)
        confirmedQuit = ticket
        scheduleTermination { [weak self] in
            guard let self, self.confirmedQuit === ticket else { return }
            guard let current = self.ordinaryWorkspace, ticket.matches(current) else {
                self.confirmedQuit = nil
                return
            }
            self.invokeTermination()
        }
        return true
    }

    private func confirmOrdinaryQuit(command: CoreCommandSubmission?) -> Bool {
        // 模态框会运行嵌套事件循环，重复退出请求不能绕过确认或叠出新弹窗。
        guard !isConfirmingTermination else { return false }
        isConfirmingTermination = true
        defer { isConfirmingTermination = false }
        let alert = Self.quitAlert(locale: terminationLocale(), ordinary: ordinaryWorkspace != nil)
        guard presentQuitConfirmation(alert) == .alertFirstButtonReturn else { return false }
        if let ordinaryWorkspace { return ordinaryWorkspace.session.prepareToTerminate(command: command) }
        return prepareWorkspaceTermination()
    }

    static func quitAlert(locale: Locale, ordinary: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string("alert.quit.title", locale: locale)
        alert.informativeText = L10n.string(ordinary ? "workspace.quit.message" : "alert.quit.message", locale: locale)
        alert.addButton(withTitle: L10n.string("footer.quit", locale: locale))
        alert.addButton(withTitle: L10n.string("alert.cancel", locale: locale))
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = "\u{1b}"
        return alert
    }
}

struct AreaChainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var statusMenu = OrdinaryStatusMenuPresentation.shared
    init() { AppStartup.requireAllowed() }

    var body: some Scene {
        let application = AppStartup.requireAllowed().showsOrdinaryStatusMenu
        let lease = statusMenu.lease
        let owner = lease?.owner ?? appDelegate
        MenuBarExtra(isInserted: statusMenu.insertion(application: application, leaseID: lease?.id)) {
            OrdinaryWorkspaceMenu(delegate: owner, isCurrent: { application || statusMenu.accepts(lease?.id, owner: owner) })
        } label: {
            statusMenu.label()
        }
        .menuBarExtraStyle(.menu)
    }
}

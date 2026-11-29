import AppKit
import LocalData
import SwiftData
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

extension FirstLaunchSeeder {
    @MainActor
    static func seedIfNeeded(container: ModelContainer, defaults: UserDefaults = .standard) {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<DailyRoutine>()
        let count = (try? context.fetchCount(descriptor)) ?? 0
        seedIfNeeded(context: context, existingCount: count, defaults: defaults)
        try? context.save()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var terminationPolicy = AppStartup.requireAllowed()
    /// 统一搜索 app.quit 经 confirmTerminationForCommand 走原确认；只在 application 分支设置。
    static weak var current: AppDelegate?
    private var terminationConfirmed = false
    private var interactiveQA: InteractiveQAWorkspace?
    private var ordinaryWorkspace: OrdinaryLibraryWorkspaceHost?
    var terminationLocale: () -> Locale = { AppPreferences.shared.resolvedLocale }
    private var isConfirmingTermination = false
    var presentQuitConfirmation: (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
    var confirmDiaryTermination: () -> Bool = {
        DiaryWindows.shared.confirmTermination(composer: .shared, context: Persistence.session.container.mainContext)
    }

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
        ordinaryWorkspace = candidate
        return candidate
    }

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
        AppPreferences.shared.applyAppAppearance()
        PrivacyVault.shared.startLifecycle()
        NSApp.setActivationPolicy(.accessory)
        Self.current = self

        AppWindows.workspaceViewProvider = {
            AnyView(
                // 开关开时取唯一装配点的工作台控制器，关时与原入口相同。
                UnifiedSearchWorkspaceRoot()
                    .appChrome()
                    .modelContainer(Persistence.session.container)
            )
        }
        AppWindows.diaryWindowsProvider = { DiaryWindows.shared.hostedWindows }
        AppWindows.clipboardWindowProvider = { ClipboardHistoryPanel.shared.hostedWindow.map { [$0] } ?? [] }

        StatusItemController.shared.popoverViewProvider = {
            AnyView(
                MenuBarPopoverView()
                    .appChrome()
                    .modelContainer(Persistence.session.container)
            )
        }

        FirstLaunchSeeder.seedIfNeeded(container: Persistence.session.container)
        StatusItemController.shared.attach(container: Persistence.session.container)
        ShortcutStore.shared.start()
        ClipboardHistorySession.shared.start()
        ClipboardHistoryPanel.shared.install()
        AppWindows.quickEntryWindowProvider = {
            [QuickEntryPanelController.shared.hostedWindow].compactMap { $0 }
        }
        NotificationScheduler.shared.start()
        CompletionUndo.shared.install()
        CalendarSync.start()
        StandardActionCatalog.bootstrapIfNeeded()
        // 只装配、不读库、不申请权限；装配失败时搜索框显示说明，其余功能照常。
        UnifiedSearchProduction.shared.start(makeServices: UnifiedSearchLiveServices.make)
        AppWindows.hideStrayWindows()
        if Persistence.session.isFallback {
            MutationFeedback.shared.reportMemoryFallback()
        }
        if CommandLine.arguments.contains("--open-workspace-shell-preview") {
            DispatchQueue.main.async {
                WorkspaceShellPreviewSettings.shared.isEnabled = true
                AppWindows.revealWorkspace()
                WorkspaceNavigation.shared.revealShellPreview()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // QA 包同样注册 areachain scheme；测试分支收到 URL 时不能触发浮窗、工作台或共享导航。
        guard AppStartup.requireAllowed() == .application else { return }
        for url in urls {
            if url.scheme == "areachain" {
                let target = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if target == "action" || target == "cli" {
                    StandardActionCatalog.bootstrapIfNeeded()
                    _ = ExternalActionGateway.shared.execute(url: url)
                } else if target == "quick-task" {
                    QuickEntryPanelController.shared.show(mode: .task)
                } else if target == "quick-diary" {
                    QuickEntryPanelController.shared.show(mode: .diary)
                } else {
                    AppWindows.revealWorkspace()
                    if target == "quadrant" {
                        WorkspaceNavigation.shared.revealTab(.quadrant)
                    } else if target == "today" {
                        WorkspaceNavigation.shared.revealTab(.today)
                    } else if target == "diary" {
                        WorkspaceNavigation.shared.revealTab(.diary)
                    }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let ordinaryWorkspace { ordinaryWorkspace.show(); return false }
        if terminationPolicy == .interactiveQA { interactiveQA?.show(); return false }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let ordinaryWorkspace { return ordinaryWorkspace.prepareToTerminate() ? .terminateNow : .terminateCancel }
        if terminationPolicy == .interactiveQA {
            do { try interactiveQA?.close(); return .terminateNow }
            catch { interactiveQA?.show(); return .terminateCancel }
        }
        guard terminationPolicy == .application else { return .terminateNow }
        // 指令已经走过下面同一套确认并得到同意；紧随其后的 terminate 不再重复弹窗。
        if terminationConfirmed { terminationConfirmed = false; return .terminateNow }
        // 模态框会运行嵌套事件循环，重复退出请求不能绕过确认或叠出新弹窗。
        guard !isConfirmingTermination else { return .terminateCancel }
        isConfirmingTermination = true
        defer { isConfirmingTermination = false }

        let alert = Self.quitAlert(locale: terminationLocale())
        guard presentQuitConfirmation(alert) == .alertFirstButtonReturn else { return .terminateCancel }
        return confirmDiaryTermination() ? .terminateNow : .terminateCancel
    }

    /// 统一搜索 app.quit：沿原退出确认（含未保存手记）；同意后记一次，供随后的 NSApp.terminate 直接放行。
    func confirmTerminationForCommand() -> NSApplication.TerminateReply {
        let reply = applicationShouldTerminate(NSApp)
        terminationConfirmed = reply == .terminateNow
        return reply
    }

    static func quitAlert(locale: Locale) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string("alert.quit.title", locale: locale)
        alert.informativeText = L10n.string("alert.quit.message", locale: locale)
        alert.addButton(withTitle: L10n.string("footer.quit", locale: locale))
        alert.addButton(withTitle: L10n.string("alert.cancel", locale: locale))
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = "\u{1b}"
        return alert
    }
}

struct AreaChainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container: ModelContainer

    init() {
        do {
            container = try AppStartup.requireAllowed().construct(application: {
                let session = Persistence.session
                StoreHealth.shared.apply(session)
                return session.container
            }, testing: AppStartup.memoryContainer, interactiveQA: AppStartup.memoryContainer)
        } catch {
            fatalError("无法打开启动容器")
        }
    }

    var body: some Scene {
        // SwiftUI App 必须有 Scene。Settings 场景会单独开窗并接走 ⌘,；
        // 这里只占一个不插入的菜单栏场景，设置改由应用菜单进入工作台。
        MenuBarExtra("AreaChain", isInserted: .constant(false)) {
            Color.clear
        }
        .modelContainer(container)
        .commands {
            if AppStartup.requireAllowed() == .application {
                AreaChainCommands()
            }
        }
    }
}

private struct AreaChainCommands: Commands {
    @Bindable private var shortcuts = ShortcutStore.shared
    @Bindable private var historyStore = ActionHistoryStore.shared

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("window.settings") {
                AppWindows.openSettings()
            }
            .keyboardShortcut(shortcuts.keyboardShortcut(for: .openSettings))
        }
        CommandGroup(after: .undoRedo) {
            Divider()
            Button("action.undo.menu") {
                _ = try? historyStore.undo(isVaultUnlocked: PrivacyVault.shared.isUnlocked)
            }
            .disabled(!historyStore.canUndo)
            Button("action.redo.menu") {
                _ = try? historyStore.redo(isVaultUnlocked: PrivacyVault.shared.isUnlocked)
            }
            .disabled(!historyStore.canRedo)
        }
    }
}

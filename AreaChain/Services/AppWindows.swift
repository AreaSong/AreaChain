import AppKit
import Observation
import SwiftUI

@MainActor
enum AppWindows {
    /// 注入的工作台主视图构造器，由 App 启动时或 Features 协调层注册
    static var workspaceViewProvider: (@MainActor () -> AnyView)?
    static var workspacePreferences: AppPreferences?
    static var diaryWindowsProvider: (@MainActor () -> [NSWindow])?
    /// 剪贴板小窗。关工作台时不能把它当成杂散窗口关掉。
    static var clipboardWindowProvider: (@MainActor () -> [NSWindow])?
    /// 极速速记小窗。关工作台时不能把它当成杂散窗口关掉。
    static var quickEntryWindowProvider: (@MainActor () -> [NSWindow])?
    /// 独立图片查看器窗口。关工作台或看图窗时参与受管窗口判断。
    static var attachmentViewerWindowProvider: (@MainActor () -> [NSWindow])?

    /// 测试替换这两处，避免为路由断言激活应用或创建窗口。
    static var activateForOpening: @MainActor () -> Void = { becomeActive() }
    static var showWorkspaceWindow: @MainActor () -> Void = { PanelWindowController.workspace.show() }

    @MainActor struct WorkspaceOpening {
        let navigation: WorkspaceNavigation
        var dismissOverlay: () -> Void
        var activate: () -> Void
        var show: () -> Void

        static var live: Self {
            .init(navigation: .shared, dismissOverlay: { StatusItemController.shared.close() },
                  activate: activateForOpening, show: showWorkspaceWindow)
        }
    }

    static func openWorkspace(tab: WorkspaceTab = .dashboard, inspecting taskID: UUID? = nil, dayKey: String? = nil,
                              opening: WorkspaceOpening? = nil) {
        let opening = opening ?? .live
        opening.dismissOverlay()
        opening.activate()
        opening.navigation.revealTab(tab, inspecting: taskID, dayKey: dayKey)
        opening.show()
    }

    /// 应用菜单、⌘, 和浮层「设置」都进入工作台设置页。
    static func openSettings(opening: WorkspaceOpening? = nil) {
        openWorkspace(tab: .settings, opening: opening)
    }

    static func openControlsPreview(localeID: String, dark: Bool) {
        activateForOpening()
        ControlsPreviewWindowController.shared.show(localeID: localeID, dark: dark)
    }

    static func revealWorkspace(opening: WorkspaceOpening? = nil) {
        let opening = opening ?? .live
        opening.dismissOverlay()
        opening.activate()
        opening.show()
    }

    static func openDiary() {
        openWorkspace(tab: .diary)
    }

    static func openCalendar() {
        openWorkspace(tab: .calendar)
    }

    static func becomeActive() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func resignIfIdle(closing: NSWindow? = nil) {
        hideStrayWindows(closing: closing)
        let leftover = panelWindows.contains { window in
            window !== closing && (window.isVisible || window.isMiniaturized)
        }
        if !leftover {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// 登记窗口以外的可见窗口不要当成「下一扇」留在前台。
    static func hideStrayWindows(closing: NSWindow? = nil) {
        let panels = Set(panelWindows.map { ObjectIdentifier($0) })
        for window in NSApp.windows {
            if window === closing { continue }
            if panels.contains(ObjectIdentifier(window)) { continue }
            guard window.canBecomeKey, window.level == .normal, window.isVisible else { continue }
            window.orderOut(nil)
        }
    }

    private static var panelWindows: [NSWindow] {
        var result: [NSWindow] = []
        var seen = Set<ObjectIdentifier>()
        let candidates = WindowRegistry.shared.openWindows.compactMap(\.hostedWindow)
            + [PanelWindowController.workspace.hostedWindow,
               ControlsPreviewWindowController.shared.hostedWindow].compactMap { $0 }
            + (diaryWindowsProvider?() ?? [])
            + (clipboardWindowProvider?() ?? [])
            + (quickEntryWindowProvider?() ?? [])
            + (attachmentViewerWindowProvider?() ?? [])
        for window in candidates where seen.insert(ObjectIdentifier(window)).inserted {
            result.append(window)
        }
        return result
    }

    static func centeredFrame(size: NSSize, in visibleFrame: NSRect) -> NSRect {
        let origin = NSPoint(
            x: round(visibleFrame.midX - size.width / 2),
            y: round(visibleFrame.midY - size.height / 2)
        )
        return NSRect(origin: origin, size: size)
    }

    static func activeScreenVisibleFrame(mouseLocation: NSPoint = NSEvent.mouseLocation) -> NSRect? {
        let screen = NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return screen?.visibleFrame
    }

    static func centerWindow(_ window: NSWindow, size: NSSize? = nil) {
        let targetSize = size ?? window.frame.size
        if let visibleFrame = activeScreenVisibleFrame() {
            window.setFrame(centeredFrame(size: targetSize, in: visibleFrame), display: true)
        } else {
            window.setContentSize(targetSize)
            window.center()
        }
    }

    @discardableResult
    static func centerWindow(_ window: NSWindow, in visibleFrame: NSRect?) -> Bool {
        guard let visibleFrame, !visibleFrame.isEmpty,
              visibleFrame.midX.isFinite, visibleFrame.midY.isFinite else { return false }
        let desired = centeredFrame(size: window.frame.size, in: visibleFrame)
        window.setFrameOrigin(desired.origin)
        let actual = window.frame
        let tolerance = 1 / max(window.backingScaleFactor, 1)
        return actual.size == desired.size
            && abs(actual.minX - desired.minX) <= tolerance && abs(actual.minY - desired.minY) <= tolerance
    }
}

@MainActor
final class PanelWindowController: BaseWindow {
    static let workspace = PanelWindowController(
        titleKey: "window.workspace",
        size: DaybookMetrics.Window.workspaceSize,
        minSize: DaybookMetrics.Window.workspaceMinSize,
        preferences: AppWindows.workspacePreferences,
        root: { AppWindows.workspaceViewProvider?() }
    )

    private let titleKey: String
    private let size: NSSize
    private let configuredMinSize: NSSize?
    private let root: @MainActor () -> AnyView?
    private let windowClosed: @MainActor (NSWindow?) -> Void
    private let preferences: AppPreferences
    private var preferenceObservation: PreferenceObservation?
    private weak var managedCloseWorkspace: CoreWorkspaceSession?
    private weak var ordinaryCloseSession: OrdinaryLibraryWorkspaceSession?
    private let windowDrafts = WorkspaceWindowDraftScope()

    override var windowID: String { "window.workspace" }
    override var windowCategory: String { "workspace" }
    override var windowTitle: String { L10n.format(titleKey, locale: preferences.resolvedLocale) }
    override var minimumContentSize: NSSize { configuredMinSize ?? size }
    override var defaultContentSize: NSSize { size }
    override var minSize: NSSize { minimumContentSize }
    override var defaultSize: NSSize { defaultContentSize }
    override var supportsPinning: Bool { false }

    init(
        titleKey: String,
        size: NSSize,
        minSize: NSSize? = nil,
        preferences: AppPreferences? = nil,
        registry: WindowRegistry? = nil,
        windowClosed: @escaping @MainActor (NSWindow?) -> Void = { closing in
            AppWindows.resignIfIdle(closing: closing)
            DispatchQueue.main.async { AppWindows.resignIfIdle(closing: closing) }
        },
        root: @escaping @MainActor () -> AnyView?
    ) {
        self.titleKey = titleKey
        self.size = size
        self.configuredMinSize = minSize
        self.root = root
        self.windowClosed = windowClosed
        self.preferences = preferences ?? .shared
        super.init(registry: registry)
        preferenceObservation = PreferenceObservation(preferences: self.preferences,
            consumer: .windowChrome, presentation: { [weak self] in self?.refreshChrome() },
            legacy: { [weak self] in self?.refreshChrome() })
    }

    override func openWindow() {
        show()
    }

    func installOrdinaryCloseSession(_ session: OrdinaryLibraryWorkspaceSession) {
        preferenceObservation?.cancel()
        preferenceObservation = nil
        ordinaryCloseSession = session
        ordinaryWorkspaceDidChange(session)
        observeOrdinaryAppearance()
    }

    func ordinaryWorkspaceDidChange(_ session: OrdinaryLibraryWorkspaceSession) {
        guard ordinaryCloseSession === session else { return }
        if isOpen { mountLifetime.advance() }
        managedCloseWorkspace = session.workspace
        installActionsForCurrentMount()
    }

    func installManagedCloseWorkspace(_ workspace: CoreWorkspaceSession) {
        if managedCloseWorkspace !== workspace {
            managedCloseWorkspace = workspace
            if isOpen { mountLifetime.advance() }
        }
        installActionsForCurrentMount()
    }

    override func hasUnsavedChangesForWindowClose(excluding submission: WindowCloseSubmission?) -> Bool {
        if let ordinaryCloseSession, ordinaryCloseSession.blocksWindowClosing(excluding: submission) { return true }
        if let managedCloseWorkspace { return managedCloseWorkspace.hasWindowCloseProtection(excluding: submission) }
        return windowDrafts.hasUnsavedWork(excluding: submission)
    }

    private func installActionsForCurrentMount() {
        guard isOpen else { return }
        if let ordinaryCloseSession {
            let scope = ManagedWindowScope.capture(registry: registry, windows: [self], current: self)
            let actions = ordinaryCloseSession.registry
            let buffer = ordinaryCloseSession.commandBuffer
            actions.register(WindowCloseAction(scope: scope, buffer: buffer, commandRegistry: actions))
            WindowGeometryAction.install(in: actions, scope: scope, buffer: buffer) { [weak self] in
                self?.hostedWindow?.screen?.visibleFrame
            }
            if let target = try? scope.resolve(nil) {
                ordinaryCloseSession.installPreferences(for: target)
                installSearchFocus(target, registry: actions, buffer: buffer, workspace: ordinaryCloseSession.workspace)
                (hostedWindow as? WorkspacePanelWindow)?.ordinarySearchShortcut =
                    StandardActionCatalog.installCoreSearchShortcut(target: target, session: ordinaryCloseSession)
            }
        } else if let managedCloseWorkspace {
            managedCloseWorkspace.installWindowClosing(registry: registry, windows: [self], current: self)
            if let target = ManagedWindowTarget(self) {
                installSearchFocus(target, registry: managedCloseWorkspace.registry,
                    buffer: managedCloseWorkspace.tasks.commandBuffer, workspace: managedCloseWorkspace)
            }
        }
    }

    private func installSearchFocus(_ target: ManagedWindowTarget, registry: ActionRegistry,
                                    buffer: CoreCommandBuffer, workspace: CoreWorkspaceSession?) {
        guard let panel = hostedWindow as? WorkspacePanelWindow else { return }
        let action = StandardActionCatalog.coreSearchFocus(target: target, registry: registry, buffer: buffer, workspace: workspace)
        registry.register(action)
        panel.coreSearchFocusAction = action
    }

    func show() {
        let shouldCenter = !(hostedWindow?.isVisible ?? false) && !(hostedWindow?.isMiniaturized ?? false)
        if hostedWindow == nil {
            guard let content = root() else {
                assertionFailure("AppWindows.workspaceViewProvider must be registered before showing workspace")
                return
            }
            let hosting = NSHostingController(rootView: content.environment(\.workspaceWindowDraftScope, windowDrafts))
            // 禁止 NSHostingController 根据 GeometryReader 的 (0,0) 理想尺寸冲掉窗口 minSize
            hosting.sizingOptions = []
            hosting.view.frame = NSRect(origin: .zero, size: size)
            let targetMinSize = minimumContentSize
            let initialFrame = AppWindows.activeScreenVisibleFrame()
                .map { AppWindows.centeredFrame(size: size, in: $0) }
                ?? NSRect(origin: .zero, size: size)
            let next = WorkspacePanelWindow(
                contentRect: initialFrame,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            next.lockedMinSize = targetMinSize
            next.contentViewController = hosting
            next.minSize = targetMinSize
            next.contentMinSize = targetMinSize
            next.titlebarAppearsTransparent = true
            next.titleVisibility = .hidden
            next.titlebarSeparatorStyle = .none
            next.toolbarStyle = .unified
            let toolbar = NSToolbar(identifier: "AreaChainWorkspaceToolbar")
            toolbar.showsBaselineSeparator = false
            next.toolbar = toolbar
            next.isMovableByWindowBackground = true
            next.isReleasedWhenClosed = false
            next.isRestorable = false
            next.delegate = self
            AppWindows.centerWindow(next, size: size)
            attachHostedWindow(next)
        }
        refreshChrome()
        guard let window = hostedWindow else { return }
        attachHostedWindow(window)
        registry.markActivated(self)
        installActionsForCurrentMount()
        let targetSize = NSSize(
            width: max(window.frame.width, size.width),
            height: max(window.frame.height, size.height)
        )
        if shouldCenter {
            AppWindows.centerWindow(window, size: targetSize)
        }
        window.makeKeyAndOrderFront(nil)
        if shouldCenter {
            AppWindows.centerWindow(window, size: targetSize)
        }
    }

    override func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !isManagedCloseRequest, ordinaryCloseSession?.blocksWindowClosing(excluding: nil) == true { return false }
        return super.windowShouldClose(sender)
    }

    override func windowWillClose(_ notification: Notification) {
        if let panel = notification.object as? WorkspacePanelWindow, panel === hostedWindow {
            panel.coreSearchFocusField = nil
            panel.coreSearchFocusOpening = nil
        }
        super.windowWillClose(notification)
        windowClosed(notification.object as? NSWindow)
    }

    private func refreshChrome() {
        let targetMinSize = minimumContentSize
        hostedWindow?.minSize = targetMinSize
        hostedWindow?.contentMinSize = targetMinSize
        hostedWindow?.title = ""
        hostedWindow?.titleVisibility = .hidden
        if ordinaryCloseSession?.preferences != nil {
            let appearance: NSAppearance? = switch preferences.appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
            hostedWindow?.appearance = appearance
        }
    }

    private func observeOrdinaryAppearance() {
        guard ordinaryCloseSession?.preferences != nil else { return }
        withObservationTracking { refreshChrome() } onChange: { [weak self] in
            Task { @MainActor in self?.observeOrdinaryAppearance() }
        }
    }
}

/// 支持通顶全尺寸内容视图（fullSizeContentView）下双击顶部 50pt 栏缩放/填满窗口，并强制锁定最小窗口尺寸
final class WorkspacePanelWindow: NSWindow {
    var lockedMinSize: NSSize = DaybookMetrics.Window.workspaceMinSize
    var businessHistoryKeys: (owner: ObjectIdentifier, perform: (NSEvent) -> Bool)?
    var coreSearchFocusAction: CoreSearchFocusAction? {
        didSet { if coreSearchFocusAction !== oldValue { coreSearchFocusOpening = nil } }
    }
    var coreSearchFocusField: CoreSearchFocusField? {
        didSet { resumeSearchFocusAfterOpening() }
    }
    var coreSearchFocusOpening: CoreSearchFocusOpening?
    var ordinarySearchShortcut: OrdinarySearchShortcut?
    var ordinaryShortcutRecording: (id: UUID, cancel: () -> Void)?
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, (firstResponder as? NSTextView)?.isEditable == true { ordinaryShortcutRecording?.cancel() }
        return accepted
    }

    override func becomeKey() {
        super.becomeKey()
        resumeSearchFocusAfterOpening()
    }

    override var minSize: NSSize {
        get {
            let superMin = super.minSize
            return NSSize(
                width: max(superMin.width, lockedMinSize.width),
                height: max(superMin.height, lockedMinSize.height)
            )
        }
        set {
            super.minSize = NSSize(
                width: max(newValue.width, lockedMinSize.width),
                height: max(newValue.height, lockedMinSize.height)
            )
        }
    }

    override var contentMinSize: NSSize {
        get {
            let superMin = super.contentMinSize
            return NSSize(
                width: max(superMin.width, lockedMinSize.width),
                height: max(superMin.height, lockedMinSize.height)
            )
        }
        set {
            super.contentMinSize = NSSize(
                width: max(newValue.width, lockedMinSize.width),
                height: max(newValue.height, lockedMinSize.height)
            )
        }
    }
    private static let interactiveAnchorIDs: Set<String> = [
        "syntax.workspace.search.bounds",
        "syntax.workspace.actions.bounds",
        "syntax.workspace.help.bounds"
    ]

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, focusCoreSearch(event) || businessHistoryKeys?.perform(event) == true { return }
        if event.type == .leftMouseDown, event.clickCount == 2,
           shouldZoomOnTitlebarDoubleClick(at: event.locationInWindow) {
            performTitlebarDoubleClickAction()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        focusCoreSearch(event) || businessHistoryKeys?.perform(event) == true || super.performKeyEquivalent(with: event)
    }

    private func focusCoreSearch(_ event: NSEvent) -> Bool {
        guard let coreSearchFocusAction, event.type == .keyDown, event.window === self else { return false }
        guard let ordinarySearchShortcut else {
            return ShortcutAction.search.defaultChord.matches(event) &&
                !OrdinarySearchShortcut.conflicts(event) && coreSearchFocusAction.invoke().success
        }
        guard let ticket = ordinarySearchShortcut.match(event), !OrdinarySearchShortcut.conflicts(event) else { return false }
        return coreSearchFocusAction.invoke(validateShortcut: {
            ordinarySearchShortcut.matches(ticket) && ordinarySearchShortcut.chord?.matches(event) == true
        }).success
    }

    private func shouldZoomOnTitlebarDoubleClick(at point: NSPoint) -> Bool {
        guard let contentView else { return false }
        let distanceFromTop = contentView.bounds.height - point.y
        guard distanceFromTop >= 0, distanceFromTop <= 50 else { return false }
        // 避开左上角系统红绿灯按钮区域
        if point.x < 96 && distanceFromTop < 42 { return false }
        // 避开原生输入框与按钮控件
        if let hitView = contentView.hitTest(point), Self.isInteractiveAppKitControl(hitView) {
            return false
        }
        // 避开顶栏中的搜索区、右侧功能按钮区与帮助按钮
        if Self.hitsInteractiveAnchor(in: contentView, windowPoint: point) {
            return false
        }
        return true
    }

    private static func isInteractiveAppKitControl(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let node = current {
            if node is NSTextField || node is NSTextView || node is NSButton
                || node is NSPopUpButton || node is NSSegmentedControl {
                return true
            }
            current = node.superview
        }
        return false
    }

    private static func hitsInteractiveAnchor(in root: NSView, windowPoint: NSPoint) -> Bool {
        guard let id = root.identifier?.rawValue else {
            return root.subviews.contains { hitsInteractiveAnchor(in: $0, windowPoint: windowPoint) }
        }
        if interactiveAnchorIDs.contains(id) {
            let rectInWindow = root.convert(root.bounds, to: nil)
            if rectInWindow.contains(windowPoint) {
                return true
            }
        }
        return root.subviews.contains { hitsInteractiveAnchor(in: $0, windowPoint: windowPoint) }
    }

    private func performTitlebarDoubleClickAction() {
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        if action == "Minimize" {
            performMiniaturize(nil)
        } else if action != "None" {
            zoom(nil)
        }
    }
}

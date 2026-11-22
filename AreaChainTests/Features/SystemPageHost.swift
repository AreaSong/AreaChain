import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import AreaChain

@MainActor
enum SystemPageHost {
    /// 挂进测试窗口的容器统一保活到进程结束：视图图在窗口拆除后异步释放，其 ModelContext 比调用方的
    /// 容器活得久；容器先释放会让同进程后续用 SwiftData 的测试碰到悬空上下文而 trap。
    private static var retainedContainers: [ModelContainer] = []

    static func window<Content: View>(
        _ content: Content,
        container: ModelContainer,
        scheme: ColorScheme,
        locale: String,
        size: NSSize,
        embedded: Bool = true,
        prefs: AppPreferences? = nil,
        suppliedWindow: NSWindow? = nil,
        resizable: Bool = false
    ) -> NSWindow {
        retainedContainers.append(container)
        let root = content
            .modelContainer(container)
            .environment(\.locale, Locale(identifier: locale))
            .environment(\.workspaceEmbedded, embedded)
            .environment(prefs ?? .shared)
            .preferredColorScheme(scheme)
            .frame(width: resizable ? nil : size.width, height: resizable ? nil : size.height)
            .transaction { $0.disablesAnimations = true }
        return makeWindow(root, size: size, appearance: NSAppearance(named: scheme == .dark ? .darkAqua : .aqua),
                          usesHostingController: resizable, suppliedWindow: suppliedWindow, resizable: resizable)
    }

    /// 动态偏好只沿生产 AppChrome 传播，不能被静态矩阵的 locale/主题/窗口外观覆盖。
    static func preferenceWindow<Content: View>(
        _ content: Content, container: ModelContainer, prefs: AppPreferences, size: NSSize
    ) -> NSWindow {
        retainedContainers.append(container)
        let root = content
            .modelContainer(container)
            .environment(\.workspaceEmbedded, true)
            .modifier(AppChrome(prefs: prefs))
            .frame(width: size.width, height: size.height)
            .transaction { $0.disablesAnimations = true }
        return makeWindow(root, size: size, appearance: nil, usesHostingController: true)
    }

    private static func makeWindow<Content: View>(
        _ root: Content, size: NSSize, appearance: NSAppearance?, usesHostingController: Bool = false,
        suppliedWindow: NSWindow? = nil, resizable: Bool = false
    ) -> NSWindow {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        // 与生产 PanelWindowController 一致，用 hosting controller 承载根视图。
        let controller = usesHostingController ? NSHostingController(rootView: root) : nil
        if resizable { controller?.sizingOptions = [] }
        let hosting = (controller?.view as? NSHostingView<Content>) ?? NSHostingView(rootView: root)
        hosting.safeAreaRegions = []
        let window = suppliedWindow ?? NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                                styleMask: resizable ? [.titled, .resizable] : [.titled],
                                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        if let controller { window.contentViewController = controller }
        else { window.contentView = hosting }
        window.setContentSize(size)
        NSApp.setActivationPolicy(.regular)
        if NativeSyntaxUI.inBackgroundSuite {
            // 后台轮：排到其他应用窗口之后、不激活，用户可以继续用电脑；要发键鼠的套件不能打这个标签。
            window.orderBack(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        return window
    }

    static func settle(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    static func release(_ window: NSWindow) {
        window.makeFirstResponder(nil)
        window.orderOut(nil)
        window.contentViewController = nil
        window.contentView = nil
    }

    static func labels(in window: NSWindow) -> String {
        elements(in: window.contentView).compactMap { element in
            (element as? NSAccessibilityProtocol)?.accessibilityLabel()
        }.joined(separator: "\n")
    }

    static func identifiers(in window: NSWindow) -> Set<String> {
        var ids = Set(elements(in: window.contentView).compactMap(identifier))
        for element in elements(in: window.contentView) {
            guard let value = (element as? NSAccessibilityProtocol)?.accessibilityValue() as? String,
                  value.contains(".") else { continue }
            ids.formUnion(value.split(separator: " ").map(String.init))
        }
        return ids
    }

    static func assertContained(_ identifiers: [String], in window: NSWindow) throws {
        let view = try #require(window.contentView)
        let bounds = view.bounds
        var frames: [String: CGRect] = [:]
        for element in elements(in: view) {
            guard let id = identifier(element), identifiers.contains(id) else { continue }
            let frame = frame(of: element, in: view, window: window)
            guard frame.width > 1, frame.height > 1, frame.intersects(bounds) else { continue }
            #expect(frame.minX >= -2 && frame.maxX <= bounds.maxX + 2, "控件超出横向范围：\(id)")
            frames[id] = frame
        }
        let keys = frames.keys.sorted()
        for index in keys.indices {
            for other in keys.dropFirst(index + 1) {
                let left = frames[keys[index]]!
                let right = frames[other]!
                if left.contains(right) || right.contains(left) { continue }
                let overlap = left.intersection(right)
                #expect(overlap.width < 4 || overlap.height < 4, "控件重叠：\(keys[index]) / \(other)")
            }
        }
    }

    private static func frame(of element: NSObject, in view: NSView, window: NSWindow) -> CGRect {
        if let child = element as? NSView, child.window === window, !child.bounds.isEmpty {
            return child.convert(child.bounds, to: view)
        }
        if let accessible = element as? NSAccessibilityProtocol {
            let screen = accessible.accessibilityFrame()
            if !screen.isEmpty { return view.convert(window.convertFromScreen(screen), from: nil) }
        }
        return .zero
    }

    private static func identifier(_ element: NSObject) -> String? {
        if let accessible = element as? NSAccessibilityProtocol, let id = accessible.accessibilityIdentifier(), !id.isEmpty {
            return id
        }
        return nil
    }

    private static func elements(in root: NSView?) -> [NSObject] {
        guard let root else { return [] }
        var queue: [NSObject] = [root]
        var result: [NSObject] = []
        var visited: Set<ObjectIdentifier> = []
        while let element = queue.popLast() {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            result.append(element)
            if let view = element as? NSView { queue.append(contentsOf: view.subviews) }
            if let accessible = element as? NSAccessibilityProtocol {
                queue.append(contentsOf: (accessible.accessibilityChildren() ?? []).compactMap { $0 as? NSObject })
            }
        }
        return result
    }
}

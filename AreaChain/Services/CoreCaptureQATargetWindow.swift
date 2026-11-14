import AppKit
import SwiftUI

/// 候选只创建完全自绘的实色窗口；构造不展示、不登记SCK，也不读取任何屏幕来源。
@MainActor final class CoreCaptureQATargetWindow: BaseWindow {
    static let canvasSize = NSSize(width: 640, height: 360)
    override var windowID: String { "window.capture.qa-target" }
    override var windowCategory: String { "qa" }
    override var supportsPinning: Bool { false }
    override var styleMask: NSWindow.StyleMask { [] }
    override var defaultSize: NSSize { Self.canvasSize }
    override var minSize: NSSize { Self.canvasSize }

    func construct() throws -> NSWindow {
        guard hostedWindow == nil else { throw CoreCaptureError.busy }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.canvasSize), styleMask: [], backing: .buffered, defer: false)
        window.isOpaque = true; window.alphaValue = 1; window.backgroundColor = .white
        window.colorSpace = .sRGB
        window.animationBehavior = .none
        window.hasShadow = false; window.isRestorable = false; window.isReleasedWhenClosed = false
        window.identifier = .init(windowID); window.delegate = self
        window.contentView = CoreCaptureQACanvas(frame: NSRect(origin: .zero, size: Self.canvasSize))
        attachHostedWindow(window)
        return window
    }
}

/// 不使用NSVisualEffectView、透明色或桌面背景，角标可独立核对输出方向与采样。
@MainActor final class CoreCaptureQACanvas: NSView {
    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill(); NSRect(x: bounds.maxX - 32, y: bounds.maxY - 32, width: 32, height: 32).fill()
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .left
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 26, weight: .bold),
            .foregroundColor: NSColor.black, .paragraphStyle: paragraph]
        ("AREACHAIN OWN QA WINDOW\nSYNTHETIC CAPTURE 640 X 360" as NSString)
            .draw(in: NSRect(x: 40, y: 110, width: 580, height: 140), withAttributes: attributes)
    }
}

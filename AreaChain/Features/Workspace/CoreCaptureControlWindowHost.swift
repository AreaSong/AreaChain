import AppKit
import SwiftUI

/// 只为截图/命令宿主声明同步pending；不改共享host调度，不在SwiftUI绘制期间发布可观察状态。
struct CoreCaptureControlWindowHost: NSViewRepresentable {
    var capture: CoreCaptureWorkspace?
    func makeCoordinator() -> Coordinator { Coordinator(capture: capture) }
    func makeNSView(context: Context) -> NSView {
        let view = ControlView()
        view.changed = { [weak coordinator = context.coordinator] window in
            guard let coordinator else { return }
            let callback = coordinator.prepareResolution(window)
            if window == nil { callback() }
            else { DispatchQueue.main.async(execute: callback) }
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.finish() }

    @MainActor final class Coordinator {
        let identity = UUID()
        private weak var capture: CoreCaptureWorkspace?
        private var active = true
        private var resolution = UUID()
        init(capture: CoreCaptureWorkspace?) {
            self.capture = capture; capture?.beginControlHost(identity)
        }
        func prepareResolution(_ window: NSWindow?) -> () -> Void {
            guard active else { return {} }
            let generation = UUID(); resolution = generation
            capture?.resolveControlHost(identity, window: nil)
            return { [weak self, weak window] in
                guard let self, self.active, self.resolution == generation else { return }
                self.capture?.resolveControlHost(self.identity, window: window)
            }
        }
        func finish() {
            guard active else { return }
            active = false; capture?.endControlHost(identity)
        }
    }
    @MainActor private final class ControlView: NSView {
        var changed: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); changed?(window) }
    }
}

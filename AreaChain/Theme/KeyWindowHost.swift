import AppKit
import SwiftUI

struct KeyWindowHost: NSViewRepresentable {
    var onResolve: (NSWindow?) -> Void
    var observesWindowMoves = false

    func makeNSView(context: Context) -> NSView {
        let view = WindowAnchor()
        view.onMove = observesWindowMoves ? onResolve : nil
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowAnchor)?.onMove = observesWindowMoves ? onResolve : nil
        DispatchQueue.main.async { onResolve(nsView.window) }
    }

    private final class WindowAnchor: NSView {
        var onMove: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onMove?(self.window)
            }
        }
    }
}

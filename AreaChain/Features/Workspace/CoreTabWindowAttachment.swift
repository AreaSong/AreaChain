import AppKit
import SwiftUI

/// 显式 Core 视图在实际窗口中持有切页资格，未挂载的会话不装配导航动作。
struct CoreTabWindowAttachment: NSViewRepresentable {
    let workspace: CoreWorkspaceSession?

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.configure(workspace) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.configure(nil) }

    final class Anchor: NSView {
        private weak var workspace: CoreWorkspaceSession?
        private var action: CoreTabAction?
        private var lease = UUID()

        func configure(_ workspace: CoreWorkspaceSession?) {
            guard self.workspace !== workspace else { return }
            revoke()
            self.workspace = workspace
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            revoke()
            attach()
        }

        private func attach() {
            guard let window, let workspace else { return }
            let lease = lease
            DispatchQueue.main.async { [weak self, weak window, weak workspace] in
                guard let self, let window, let workspace, self.lease == lease, self.window === window else { return }
                let action = CoreTabAction(workspace: workspace) { [weak self, weak window] in
                    guard let self, let window, self.lease == lease, self.window === window else { return nil }
                    return window
                }
                self.action = action
                workspace.registry.register(action)
            }
        }

        private func revoke() {
            lease = UUID()
            if let action, let registry = workspace?.registry {
                DispatchQueue.main.async { [weak registry] in
                    if registry?.action(for: action.id) === action { registry?.unregister(action.id) }
                }
            }
            action = nil
        }
    }
}

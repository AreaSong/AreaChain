import AppKit
import SwiftUI

/// 路由仅安装在承载当前 Core 会话的原工作台窗口。
struct WorkspaceBusinessHistoryKeys: NSViewRepresentable {
    let workspace: CoreWorkspaceSession?

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.configure(workspace) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        private weak var workspace: CoreWorkspaceSession?
        private weak var attached: WorkspacePanelWindow?

        func configure(_ workspace: CoreWorkspaceSession?) {
            if self.workspace !== workspace { detach() }
            self.workspace = workspace
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            attach()
        }

        private func attach() {
            guard attached == nil, workspace?.businessHistory != nil, let panel = window as? WorkspacePanelWindow else { return }
            attached = panel
            panel.businessHistoryKeys = (ObjectIdentifier(self), { [weak self] in self?.perform($0) ?? false })
        }

        func detach() {
            if attached?.businessHistoryKeys?.owner == ObjectIdentifier(self) { attached?.businessHistoryKeys = nil }
            attached = nil
        }

        private func perform(_ event: NSEvent) -> Bool {
            guard event.type == .keyDown, let panel = attached, event.window === panel, panel.isKeyWindow,
                  panel.businessHistoryKeys?.owner == ObjectIdentifier(self), let root = panel.contentView, isDescendant(of: root),
                  let workspace, workspace.businessHistory != nil else { return false }
            let flags = event.modifierFlags.intersection([.command, .shift, .control, .option, .function])
            guard event.charactersIgnoringModifiers?.lowercased() == "z",
                  flags == .command || flags == [.command, .shift] else { return false }
            let responder = panel.firstResponder, redo = flags.contains(.shift)
            if let editor = responder as? NSTextView { return Self.performTextUndo(in: editor, redo: redo) }
            guard !(responder is NSText), !(responder is NSTextField), !(responder is NSTextInputClient) else { return false }
            if !event.isARepeat { workspace.invokeBusinessHistory(redo ? .redo : .undo) }
            return true
        }

        private static func performTextUndo(in editor: NSTextView, redo: Bool) -> Bool {
            // 隔离工作台可以直接接收窗口事件。此时沿文本编辑器自己的 AppKit 撤销管理器。
            guard !editor.hasMarkedText(), let manager = editor.undoManager else { return false }
            if redo {
                if manager.canRedo { manager.redo() }
            } else if manager.canUndo { manager.undo() }
            return true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

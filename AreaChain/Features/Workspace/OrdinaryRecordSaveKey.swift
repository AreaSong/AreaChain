import AppKit
import SwiftUI

/// 正文编辑器视图离开后，原窗口不再有该次保存的目标。
struct OrdinaryRecordSaveKey: NSViewRepresentable {
    let library: OrdinaryLibraryWorkspaceSession
    let workspace: CoreWorkspaceSession
    let editor: CoreDocumentEditorSession
    let submit: () -> Bool
    private let tab: UUID
    private let ports: (workspace: UUID, record: UUID)

    init(library: OrdinaryLibraryWorkspaceSession, workspace: CoreWorkspaceSession, editor: CoreDocumentEditorSession,
         submit: @escaping () -> Bool) {
        self.library = library; self.workspace = workspace; self.editor = editor; self.submit = submit
        tab = workspace.navigation.tabGeneration
        ports = (workspace.tasks.documentPortGeneration, workspace.records.documentPortGeneration)
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.configure { [weak library, weak workspace, weak editor] event, panel in
            guard let library, let workspace, let editor, library.workspace === workspace,
                  let binding = library.preferences?.ordinaryShortcuts?[.saveDiary],
                  !event.isARepeat, let ticket = binding.match(event),
                  !OrdinarySearchShortcut.conflicts(event, for: .saveDiary), binding.matches(ticket),
                  Self.canSave(workspace: workspace, editor: editor, panel: panel, tab: tab,
                               ports: ports) else { return false }
            _ = submit()
            return true
        }
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    private static func canSave(workspace: CoreWorkspaceSession, editor: CoreDocumentEditorSession, panel: WorkspacePanelWindow,
                                tab: UUID, ports: (workspace: UUID, record: UUID)) -> Bool {
        let records = workspace.records
        guard workspace.showsPlanLocation(.tab(.diary)), workspace.navigation.tabGeneration == tab,
              workspace.navigation.selectedTagID == nil, !workspace.navigation.isShowingShellPreview,
              workspace.tasks.documentEditingAvailable, workspace.tasks.documentPortGeneration == ports.workspace,
              records.documentPortGeneration == ports.record, records.recycling.mode == .active,
              workspace.referencePicker == nil, panel.attachedSheet == nil,
              editor.pending == nil, !records.pendingReferences.contains(editor.baseline.owner.object) else { return false }
        if let focused = panel.firstResponder as? NSTextView, DaybookTextEditing.isProtected(focused) { return false }
        if let textInput = panel.firstResponder as? NSTextInputClient, textInput.hasMarkedText() { return false }
        if let active = records.activeDraft { return active.document === editor && active.isDirty }
        return !records.isCreatorHeld && records.creator.document === editor && records.creator.isDirty
    }

    final class Anchor: NSView {
        private weak var attached: WorkspacePanelWindow?
        private var action: ((NSEvent, WorkspacePanelWindow) -> Bool)?

        func configure(_ action: @escaping (NSEvent, WorkspacePanelWindow) -> Bool) {
            self.action = action
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            attach()
        }

        private func attach() {
            guard attached == nil, let panel = window as? WorkspacePanelWindow, action != nil else { return }
            attached = panel
            panel.ordinaryRecordSaveKey = (ObjectIdentifier(self), { [weak self] event in self?.perform(event) ?? false })
        }

        private func perform(_ event: NSEvent) -> Bool {
            guard let panel = attached, panel.isKeyWindow, panel.isVisible, event.type == .keyDown, event.window === panel,
                  panel.ordinaryShortcutRecording == nil, panel.ordinaryRecordSaveKey?.owner == ObjectIdentifier(self),
                  let root = panel.contentView, isDescendant(of: root), !isHiddenOrHasHiddenAncestor,
                  !visibleRect.isEmpty else { return false }
            return action?(event, panel) == true
        }

        func detach() {
            if attached?.ordinaryRecordSaveKey?.owner == ObjectIdentifier(self) { attached?.ordinaryRecordSaveKey = nil }
            attached = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

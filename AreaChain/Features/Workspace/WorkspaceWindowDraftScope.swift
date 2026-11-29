import AppKit
import SwiftUI

/// 只询问挂载到原工作台的草稿所有者。窗口动作持有的是布尔检查，不接收草稿内容。
@MainActor final class WorkspaceWindowDraftScope {
    private var probes: [UUID: @MainActor (WindowCloseSubmission?) -> Bool] = [:]

    func install(_ id: UUID, check: @escaping @MainActor (WindowCloseSubmission?) -> Bool) { probes[id] = check }
    func remove(_ id: UUID) { probes.removeValue(forKey: id) }
    func hasUnsavedWork(excluding submission: WindowCloseSubmission?) -> Bool {
        probes.values.contains { $0(submission) }
    }
}

@MainActor func hasRetainedWorkspaceDrafts(_ drafts: EditDrafts, navigation: WorkspaceNavigation,
                                          todos: [TodoItem], routines: [DailyRoutine]) -> Bool {
    if !navigation.todayDraft.isEmpty || !drafts.notes.isEmpty { return true }
    guard !drafts.titles.isEmpty else { return false }
    var titles: [String: String] = [:]
    for todo in todos {
        titles[EditDrafts.key(todo: todo.id)] = todo.title
        for step in todo.subtasks { titles[EditDrafts.key(subtask: step.id)] = step.title }
    }
    for routine in routines {
        titles["routine-\(routine.id)"] = routine.title
        for step in routine.subtaskTemplates { titles["routine-subtask-\(step.id)"] = step.title }
    }
    return drafts.titles.contains { key, value in
        if let saved = titles[key] { return !saved.utf8.elementsEqual(value.utf8) }
        return !value.isEmpty
    }
}

extension EnvironmentValues {
    @Entry var workspaceWindowDraftScope: WorkspaceWindowDraftScope? = nil
}

extension View {
    func windowCloseDraft(active: Bool = true, _ check: @escaping @MainActor () -> Bool) -> some View {
        windowCloseInput(active: active) { _ in check() }
    }

    func windowCloseInput(active: Bool = true, _ check: @escaping @MainActor (WindowCloseSubmission?) -> Bool) -> some View {
        modifier(WindowCloseInputProbe(active: active, check: check))
    }
}

private struct WindowCloseInputProbe: ViewModifier {
    @Environment(\.workspaceWindowDraftScope) private var scope
    let active: Bool
    let check: @MainActor (WindowCloseSubmission?) -> Bool

    func body(content: Content) -> some View {
        content.background {
            if active, let scope { WindowCloseDraftAnchor(scope: scope, check: check) }
        }
    }
}

private struct WindowCloseDraftAnchor: NSViewRepresentable {
    let scope: WorkspaceWindowDraftScope
    let check: @MainActor (WindowCloseSubmission?) -> Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.bind(scope, check: check) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        private weak var scope: WorkspaceWindowDraftScope?
        private let probeID = UUID()

        func bind(_ scope: WorkspaceWindowDraftScope, check: @escaping @MainActor (WindowCloseSubmission?) -> Bool) {
            if self.scope !== scope { detach() }
            self.scope = scope
            scope.install(probeID) { [weak self] submission in self?.window != nil && check(submission) }
        }

        func detach() {
            scope?.remove(probeID)
            scope = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

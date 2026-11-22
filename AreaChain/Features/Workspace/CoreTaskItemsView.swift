import ApplicationCore
import SwiftUI

/// 共享核心替换原工作台全部事项的数据入口；仅在显式装配会话时呈现。
struct CoreTaskItemsView: View {
    @Environment(\.locale) private var locale
    @Bindable var session: CoreTaskSession
    var workspace: CoreWorkspaceSession?
    @State private var focused = false
    @State private var bodyFocused = false

    var body: some View {
        DaybookPage(title: "tab.allItems", systemImage: "list.bullet", minWidth: 480, minHeight: 480) {
            ScrollView {
              VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookInputShell(kind: .composer, focused: focused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $session.createTitle, placeholder: L10n.string("core.tasks.title", locale: locale), focus: $focused,
                    onSubmit: create, allowsShiftNewline: false)
            }, trailing: {
                Button("core.task.create", action: create).buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            })
            CoreTaskBodyInput(text: $session.createBody, focused: $bodyFocused, submit: create)
                .frame(height: DaybookMetrics.inputHeight * 2)
            Text(verbatim: session.feedbackText(locale: locale)).font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary).accessibilityIdentifier("core.tasks.feedback")
            if session.hasPendingWrite {
                HStack {
                    Button("core.task.resolve") { session.invoke(.resolve) }
                    Button("core.task.retry") { session.invoke(.retry) }
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            if let draft = session.activeEditDraft {
                CoreTaskEditor(session: session, draft: draft, workspace: workspace)
            }
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    ForEach(session.visibleItems, id: \.occurrence.reference) { item in
                        CoreTaskItemRow(session: session, item: item)
                    }
                    if session.next != nil {
                        Button("core.task.more") { session.invoke(.more) }
                    }
                }
              }
            }
        }
        .workspaceHeader(actions: [
            .init(id: "task.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise", perform: { session.invoke(.refresh) }),
            .init(id: "task.reconnect", title: "core.task.reconnect", systemImage: "externaldrive", perform: { session.invoke(.reconnect) })
        ])
    }

    private func create() {
        session.createFromDraft()
    }
}

private struct CoreTaskItemRow: View {
    @Bindable var session: CoreTaskSession
    let item: TaskAggregateSnapshot

    var body: some View {
        HStack(spacing: DaybookSpacing.sm) {
            Button {
                session.invoke(item.occurrence.state == .completed ? .reopen : .complete,
                    input: .init(target: item.occurrence.reference))
            } label: {
                Image(systemName: item.occurrence.state == .completed ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityLabel(Text(item.occurrence.state == .completed ? "core.task.reopen" : "core.task.complete"))
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Text(item.definition.title).font(DaybookType.body).foregroundStyle(DaybookPalette.text.primary)
                CoreTaskTimingRows(timing: item.occurrence.timing)
            }
            Spacer()
            Button("core.task.edit") { session.invoke(.open, input: .init(target: item.occurrence.reference, snapshot: item)) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
        .padding(DaybookSpacing.sm)
        .background(DaybookPalette.fill.surface, in: RoundedRectangle(cornerRadius: DaybookRadius.card))
    }
}

private struct CoreTaskBodyInput: View {
    @Environment(\.locale) private var locale
    @Binding var text: String
    @Binding var focused: Bool
    var submit: () -> Void
    @State private var autocomplete = SyntaxAutocompleteState()

    var body: some View {
        DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextEditor(text: $text, focused: $focused,
                placeholder: L10n.string("core.tasks.body", locale: locale), autocomplete: autocomplete,
                availableTags: [], highlightsSyntax: false, onSubmit: submit)
        }, trailing: { EmptyView() })
    }
}

private struct CoreTaskEditor: View {
    @Environment(\.locale) private var locale
    @Bindable var session: CoreTaskSession
    @Bindable var draft: CoreTaskEditDraft
    var workspace: CoreWorkspaceSession?
    @State private var titleFocused = false
    @State private var bodyFocused = false

    var body: some View {
        VStack(spacing: DaybookSpacing.sm) {
            DaybookInputShell(kind: .editor, focused: titleFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $draft.title, placeholder: L10n.string("core.tasks.title", locale: locale),
                    focus: $titleFocused, onSubmit: save, allowsShiftNewline: false)
            }, trailing: { EmptyView() })
            if session.taskParents.isEnabled { CoreTaskParentDetails(session: session) }
            CoreDocumentEditor(editor: draft.document, actions: editorActions)

        }
    }

    private var editorActions: CoreDocumentEditorActions {
        if let workspace { return workspace.documentActions(draft.document, save: save, discard: discard) }
        return .init(apply: { operation in
            do { try CoreDocumentOperations.apply(operation, to: draft.document) }
            catch { session.reportFeedback("content.operation.failed") }
        }, save: save, discard: discard, insertReference: {}, changeReference: { _ in },
            openReference: { _ in }, locate: { _ in }, referenceTitle: { _ in "↗" })
    }
    private func save() { session.invoke(.draftSave, input: .init(target: draft.baseline.occurrence.reference)) }
    private func discard() { session.invoke(.draftDiscard, input: .init(target: draft.baseline.occurrence.reference)) }
}

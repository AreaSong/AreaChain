import ApplicationCore
import SwiftUI

/// 共享核心替换原工作台全部事项的数据入口；仅在显式装配会话时呈现。
struct CoreTaskItemsView: View {
    @Environment(\.locale) private var locale
    @Bindable var session: CoreTaskSession
    @State private var focused = false
    @State private var bodyFocused = false

    var body: some View {
        DaybookPage(title: "tab.allItems", systemImage: "list.bullet", minWidth: 480, minHeight: 480) {
            DaybookInputShell(kind: .composer, focused: focused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $session.createTitle, placeholder: L10n.string("core.tasks.title", locale: locale), focus: $focused,
                    onSubmit: create, allowsShiftNewline: false)
            }, trailing: {
                Button("core.task.create", action: create).buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            })
            CoreTaskBodyInput(text: $session.createBody, focused: $bodyFocused, submit: create)
                .frame(height: DaybookMetrics.inputHeight * 2)
            Text(LocalizedStringKey(session.messageKey)).font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary).accessibilityIdentifier("core.tasks.feedback")
            if session.pendingRequest != nil {
                HStack {
                    Button("core.task.resolve") { session.invoke(.resolve) }
                    Button("core.task.retry") { session.invoke(.retry) }
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            if let draft = session.activeEditDraft {
                CoreTaskEditor(session: session, draft: draft)
            }
            ScrollView {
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
        .workspaceHeader(actions: [
            .init(id: "task.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise", perform: { session.invoke(.refresh) }),
            .init(id: "task.reconnect", title: "core.task.reconnect", systemImage: "externaldrive", perform: { session.invoke(.reconnect) })
        ])
    }

    private func create() {
        session.createFromDraft()
    }
}

struct CoreTaskCommandInput: View {
    @Environment(\.locale) private var locale
    @Bindable var session: CoreTaskSession
    var minimumWidth: CGFloat
    @State private var focused = false

    var body: some View {
        DaybookInputShell(kind: .search, focused: focused, leading: {
            Image(systemName: "magnifyingglass").foregroundStyle(DaybookPalette.text.secondary)
        }, field: {
            DaybookTextField(text: $session.commandDraft, placeholder: L10n.string("core.tasks.search", locale: locale), focus: $focused,
                onSubmit: { session.submitCommand() }, allowsShiftNewline: false)
        }, trailing: { EmptyView() })
        .frame(minWidth: minimumWidth)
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
            Text(item.definition.title).font(DaybookType.body).foregroundStyle(DaybookPalette.text.primary)
            Spacer()
            Button("core.task.edit") { session.beginEditing(item) }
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
    @State private var titleFocused = false
    @State private var bodyFocused = false

    var body: some View {
        VStack(spacing: DaybookSpacing.sm) {
            DaybookInputShell(kind: .editor, focused: titleFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $draft.title, placeholder: L10n.string("core.tasks.title", locale: locale),
                    focus: $titleFocused, onSubmit: save, allowsShiftNewline: false)
            }, trailing: { EmptyView() })
            CoreTaskBodyInput(text: $draft.body, focused: $bodyFocused, submit: save)
                .frame(height: DaybookMetrics.inputHeight * 2)
            HStack {
                Button("core.tasks.save", action: save)
                Button("alert.cancel") { session.cancelEditing() }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
    }

    private func save() {
        session.save(draft)
    }
}

import ApplicationCore
import Domain
import SwiftUI

struct CoreTrashPage: View {
    let workspace: CoreWorkspaceSession
    @Bindable var trash: CoreTrashSession
    @Environment(\.locale) private var locale
    @State private var text = ""
    @State private var filter: ContentSearchObjectKind?
    @State private var focused = false

    var body: some View {
        DaybookPage(title: "window.trash", systemImage: "trash") {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    queryControls
                    Text(LocalizedStringKey(trash.messageKey)).font(DaybookType.caption)
                        .accessibilityIdentifier("core.trash.feedback")
                    CoreCommandFeedbackText(session: workspace.tasks, alongside: trash.messageKey)
                    if trash.items.isEmpty, trash.query != nil, trash.work == nil, trash.messageKey == "core.trash.ready" {
                        DaybookEmptyState(title: trash.next == nil ? "core.trash.empty" : "core.trash.scanning",
                            compact: true, alignment: .leading)
                    }
                    results
                    if let ticket = CoreTrashMoreTicket(session: trash, workspace: workspace) {
                        Button("core.trash.more") { workspace.invokeTrash(.more, input: .init(moreTicket: ticket)) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                            .accessibilityIdentifier("core.trash.more")
                            .disabled(trash.work != nil)
                    }
                }
                .padding(DaybookSpacing.md)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.trash.page")
        .onAppear {
            text = trash.query?.text.text ?? ""; filter = trash.query?.kind
            if trash.work == nil { workspace.reloadTrash() }
        }
    }

    private var queryControls: some View {
        let options: [DaybookPickerOption<ContentSearchObjectKind?>] = [.init(nil, "core.trash.allKinds")] +
            Self.kinds.map { .init($0, String.LocalizationValue(Self.label($0))) }
        let generation = trash.generation, tab = workspace.navigation.tabGeneration
        return VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack(spacing: DaybookSpacing.sm) {
                DaybookInputShell(kind: .search, focused: focused, leading: { EmptyView() }, field: {
                    DaybookTextField(text: $text, placeholder: L10n.string("core.trash.query", locale: locale), focus: $focused,
                        onSubmit: search, allowsShiftNewline: false)
                        .accessibilityIdentifier("core.trash.query")
                }, trailing: { EmptyView() })
                Button("core.trash.find", action: search)
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.trash.find")
            }
            HStack(spacing: DaybookSpacing.md) {
                DaybookPicker("core.trash.kind", selection: $filter, options: options)
                DaybookPicker("core.trash.sort", selection: Binding(
                    get: { trash.query?.sort ?? .recent }, set: { sort in
                        guard generation == trash.generation, tab == workspace.navigation.tabGeneration else { return }
                        applySort(sort)
                    }
                ), options: [.init(.recent, "core.trash.sort.recent"), .init(.name, "core.trash.sort.name")])
                    .id(generation)
                    .accessibilityIdentifier("core.trash.sort")
            }
        }
    }

    private var results: some View {
        LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if trash.query?.sort == .name {
                ForEach(Self.kinds, id: \.rawValue) { kind in
                    let rows = trash.items.filter { $0.kind == kind }
                    if !rows.isEmpty {
                        DaybookSectionHeader(title: LocalizedStringKey(Self.label(kind)), icon: Self.icon(kind))
                        ForEach(rows, id: \.tombstone.object) { row($0, showsKind: false) }
                    }
                }
            } else {
                ForEach(trash.items, id: \.tombstone.object) { row($0, showsKind: true) }
            }
        }
    }

    private func row(_ item: TrashListItem, showsKind: Bool) -> some View {
        let ticket = CoreTrashRowTicket(item: item, session: trash, workspace: workspace)
        let id = item.tombstone.object.object.rawValue.uuidString
        return HStack(spacing: DaybookSpacing.sm) {
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                if let name = item.name { Text(verbatim: name).textSelection(.enabled) }
                else { Text("content.untitled") }
                HStack(spacing: DaybookSpacing.xs) {
                    if showsKind { Text(LocalizedStringKey(Self.label(item.kind))) }
                    Text(item.recycledAt.value, format: .dateTime.year().month().day().hour().minute().locale(locale))
                        .accessibilityIdentifier("core.trash.time." + id)
                }
                .font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary)
            }
            Spacer()
            Button("core.trash.inspect") { workspace.invokeTrash(.inspect, input: .init(ticket: ticket)) }
                .accessibilityIdentifier("core.trash.inspect." + id)
            Button("core.trash.restore") { workspace.invokeTrash(.restore, input: .init(ticket: ticket)) }
                .accessibilityIdentifier("core.trash.restore." + id)
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .padding(DaybookSpacing.sm)
        .daybookSurface(.card)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.trash.row." + id)
    }

    private func search() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        workspace.invokeTrash(query.isEmpty ? .list : .find, input: .init(text: query, kind: filter))
    }

    private func applySort(_ sort: TrashSort) {
        let current = trash.query
        guard current?.sort != sort else { return }
        let text = current?.text.text ?? ""
        workspace.invokeTrash(text.isEmpty ? .list : .find, input: .init(text: text, kind: current?.kind, sort: sort))
    }

    static let kinds: [ContentSearchObjectKind] = [.task, .record, .resource, .bookmark, .collection, .tag]
    static func label(_ kind: ContentSearchObjectKind) -> String { "core.trash.kind." + kind.rawValue }
    private static func icon(_ kind: ContentSearchObjectKind) -> String {
        switch kind {
        case .task: "checklist"
        case .record: "note.text"
        case .resource: "paperclip"
        case .bookmark: "bookmark"
        case .collection: "folder"
        case .tag: "tag"
        }
    }
}

extension CoreWorkspaceSession {
    func trashHeader(_ current: WorkspaceHeaderContent) -> WorkspaceHeaderContent {
        guard let inspection = currentTrashInspection else { return current }
        let action = WorkspaceHeaderAction(id: "trash.back", title: "core.trash.back", systemImage: "arrow.left", perform: { [weak self] in
            self?.invokeTrash(.back, input: .init(returnSource: inspection))
        })
        return .init(actions: [action] + current.actions, status: current.status)
    }
}

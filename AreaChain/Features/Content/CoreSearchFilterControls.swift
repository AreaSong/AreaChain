import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreSearchFilterControls: View {
    @Environment(\.locale) private var locale
    let workspace: CoreWorkspaceSession
    @Binding var isPresented: Bool
    @State private var types: Set<ContentSearchObjectKind>
    @State private var selectedTags: Set<ObjectRef>
    @State private var presentation = UUID()

    init(workspace: CoreWorkspaceSession, isPresented: Binding<Bool>) {
        self.workspace = workspace
        _isPresented = isPresented
        _types = State(initialValue: workspace.search?.query?.types ?? [])
        _selectedTags = State(initialValue: workspace.search?.query?.directTags ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(label("content.search.filters")).font(DaybookType.headline)
            CoreSearchFilterFields(workspace: workspace, kinds: ContentSearchObjectKind.allCases,
                types: $types, selectedTags: $selectedTags, identifierPrefix: "content.search.filter",
                moreIdentifier: "content.search.filters.moreTags")
            HStack {
                Button(label("content.search.filters.reset")) { types = []; selectedTags = [] }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                Spacer()
                Button(label("content.search.filters.apply"), action: apply)
                    .buttonStyle(DaybookButtonStyle(.active, size: .compact))
                    .accessibilityIdentifier("content.search.filters.apply")
            }
            Text(label("content.search.filters.hint")).font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary)
            if workspace.search?.phase == .unavailableTag { Text(label("content.search.unavailableTag")).font(DaybookType.caption) }
        }
        .padding(DaybookSpacing.md)
        .frame(minWidth: 280)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.search.filters.controls")
        .onDisappear { presentation = UUID() }
    }

    private func label(_ key: String) -> String { L10n.string(String.LocalizationValue(key), locale: locale) }

    private func apply() {
        let draft = workspace.tasks.commandBuffer.text
        let text: String
        if case .search = try? CommandParser.parse(draft) { text = draft }
        else { text = workspace.search?.query?.text ?? "" }
        let query = ContentSearchQuery(library: workspace.library, text: text, localeIdentifier: workspace.searchLocaleIdentifier,
            types: types.isEmpty ? nil : types, directTags: selectedTags)
        if !query.hasConditions {
            workspace.invokeSearch(.clear)
            isPresented = false
            return
        }
        guard workspace.invokeSearch(.query, input: .init(query: query)), let search = workspace.search,
              let work = search.pendingOperation else { return }
        let id = search.operationID, shown = presentation
        Task { @MainActor in
            await work.value
            if presentation == shown, search.completedOperation == id { isPresented = false }
        }
    }
}

struct CoreSearchFilterFields: View {
    @Environment(\.locale) private var locale
    let workspace: CoreWorkspaceSession
    let kinds: [ContentSearchObjectKind]
    @Binding var types: Set<ContentSearchObjectKind>
    @Binding var selectedTags: Set<ObjectRef>
    let identifierPrefix: String
    let moreIdentifier: String
    @State private var tagListFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(label("content.search.filters.types")).font(DaybookType.label)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                ForEach(kinds, id: \.self) { kind in
                    let active = types.contains(kind)
                    Button {
                        if active { types.remove(kind) } else { types.insert(kind) }
                    } label: {
                        Text(verbatim: label("core.trash.kind." + kind.rawValue))
                    }.buttonStyle(DaybookButtonStyle(active ? .active : .quiet, size: .compact))
                        .accessibilityAddTraits(active ? [.isSelected] : [])
                        .accessibilityIdentifier(identifierPrefix + ".type." + kind.rawValue)
                }
            }
            if let tags = workspace.tags { tagChoices(tags) }
        }
    }

    private func tagChoices(_ tags: CoreTagsSession) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text(label("content.search.filters.tags")).font(DaybookType.label)
            if tagListFailed { Text(label("core.tags.unavailable")).font(DaybookType.caption) }
            ScrollView {
                CoreTagCatalogRows(items: tags.activeCatalog, next: tags.nextActiveTag, identifier: identifierPrefix + ".tag",
                                   moreIdentifier: moreIdentifier, selected: selectedTags) { tag in
                    let object = tag.reference.object
                    if selectedTags.contains(object) { selectedTags.remove(object) }
                    else if selectedTags.count < ContentSearchQuery.maximumDirectTags { selectedTags.insert(object) }
                } more: { cursor in
                    loadTags(tags, after: cursor)
                }
            }.frame(maxHeight: DaybookMetrics.inputHeight * 5)
        }
        .task(id: tags.updates) { loadTags(tags) }
    }

    private func label(_ key: String) -> String { L10n.string(String.LocalizationValue(key), locale: locale) }

    private func loadTags(_ tags: CoreTagsSession, after cursor: TagCursor? = nil) {
        do { try tags.loadActiveCatalog(after: cursor); tagListFailed = false }
        catch { tagListFailed = true }
    }
}

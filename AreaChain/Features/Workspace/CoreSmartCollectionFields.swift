import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreSmartCollectionFields: View {
    @Environment(\.locale) private var locale
    let workspace: CoreWorkspaceSession
    @Binding var query: ContentSearchQuery?
    let identifier: String
    @State private var focused = false

    var body: some View {
        if let current = query {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                DaybookInputShell(kind: .search, focused: focused, leading: { EmptyView() }, field: {
                    DaybookTextField(text: Binding(get: { query?.text ?? current.text }, set: { revise(text: $0) }),
                        placeholder: L10n.string("collections.smart.text", locale: locale), focus: $focused, onSubmit: {},
                        allowsShiftNewline: false)
                }, trailing: { EmptyView() }).accessibilityIdentifier(identifier + ".text")
                CoreSearchFilterFields(workspace: workspace,
                    kinds: ContentSearchObjectKind.allCases.filter(CollectionSnapshot.smartTypes.contains),
                    types: Binding(get: { query?.types ?? CollectionSnapshot.smartTypes },
                        set: { revise(types: $0.isEmpty ? CollectionSnapshot.smartTypes : $0) }),
                    selectedTags: Binding(get: { query?.directTags ?? [] }, set: { revise(tags: $0) }),
                    identifierPrefix: identifier + ".filter", moreIdentifier: identifier + ".moreTags")
            }
        }
    }

    private func revise(text: String? = nil, types: Set<ContentSearchObjectKind>? = nil, tags: Set<ObjectRef>? = nil) {
        guard let old = query else { return }
        query = .init(library: old.library, text: text ?? old.text, localeIdentifier: old.localeIdentifier,
            types: types ?? old.types, directTags: tags ?? old.directTags)
    }
}

struct CoreSmartCollectionResults: View {
    @Environment(\.locale) private var locale
    let workspace: CoreWorkspaceSession
    let selected: CoreSmartCollectionSearch

    var body: some View {
        let session = selected.session, source = session.source
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                Text("collections.smart.results").font(DaybookType.headline)
                Spacer()
                Button("content.search.retry") {
                    workspace.invokeCollection(.refreshQuery, input: .init(target: .reference(selected.snapshot.reference.object), searchSource: source))
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("collection.refresh-query")
            }
            Text(LocalizedStringKey(session.phase.messageKey)).font(DaybookType.caption)
                .accessibilityIdentifier("collection.query.feedback")
            if let snapshot = session.snapshot {
                Text(L10n.format("content.search.count", locale: locale, session.items.count, snapshot.knownCount))
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            }
            ForEach(session.items, id: \.object.object) { hit in
                CoreContentSearchHitRow(hit: hit, identifier: "collection.query.open") { location in
                    workspace.invokeCollection(.openResult, input: .init(searchSource: source, searchResult: hit.object.object, searchLocation: location))
                }
            }
            if session.next != nil {
                Button("content.search.action.next") {
                    workspace.invokeCollection(.moreResults, input: .init(searchSource: source))
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("collection.more-results")
            }
        }
    }
}

struct CoreSmartCollectionQuerySummary: View {
    let workspace: CoreWorkspaceSession
    let value: CollectionSnapshot
    @State private var names: [String] = []
    @State private var unavailable = false

    var body: some View {
        if let query = value.query {
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Text("collections.kind.smart").font(DaybookType.caption)
                if query.hasText { Text(verbatim: query.text).textSelection(.enabled) }
                ForEach(ContentSearchObjectKind.allCases.filter { query.types?.contains($0) == true }, id: \.self) { kind in
                    Text(LocalizedStringKey("core.trash.kind." + kind.rawValue)).font(DaybookType.caption)
                }
                ForEach(names, id: \.self) { Text(verbatim: $0).font(DaybookType.caption) }
                if unavailable { Text("content.search.unavailableTag").font(DaybookType.caption) }
            }.task(id: value.reference) {
                let found = query.directTags.compactMap { reference in
                    try? workspace.tags?.port.readTag(.reference(reference))
                }.filter { !$0.isRecycled }
                names = found.map(\.name).sorted()
                unavailable = found.count != query.directTags.count
            }
        }
    }
}

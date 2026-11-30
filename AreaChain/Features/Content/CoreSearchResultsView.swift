import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

/// 同一工作台内容槽中的只读结果；每对象一行，所有定位交已注册动作与权威复核。
struct CoreSearchResultsView: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var search: CoreSearchSession
    @Environment(\.locale) private var locale

    var body: some View {
        let source = search.source
        return DaybookPage(title: "workspace.search.title", systemImage: "magnifyingglass") {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                if let query = search.query {
                    if query.hasText { Text(verbatim: query.text).font(DaybookType.title).textSelection(.enabled) }
                    if query.hasFilters { Text("content.search.filters.applied").font(DaybookType.caption) }
                }
                Text(LocalizedStringKey(search.isOpening ? "content.search.opening" : search.phase.messageKey))
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("content.search.feedback")
                CoreCommandFeedbackText(session: workspace.tasks, alongside: search.isOpening ? "content.search.opening" : search.phase.messageKey)
                if let snapshot = search.snapshot {
                    Text(L10n.format("content.search.count", locale: locale, search.items.count, snapshot.knownCount))
                        .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    ForEach(search.items, id: \.object.object) { hit in
                        CoreContentSearchHitRow(hit: hit) { location in
                            workspace.invokeSearch(.open, input: .init(object: hit.object.object, location: location, source: source))
                        }
                    }
                    if search.next != nil {
                        Button("content.search.action.next") { workspace.invokeSearch(.next, input: .init(source: source)) }
                            .disabled(search.phase == .searching || search.isOpening)
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    }
                }
            }
        }
        .workspaceHeader(actions: [
            .init(id: "search.query", title: "content.search.retry", systemImage: "arrow.clockwise",
                  perform: { workspace.invokeSearch(.query, input: .init(query: search.query, source: source)) }),
            .init(id: "search.cancel", title: "content.search.action.cancel", systemImage: "stop",
                  isEnabled: search.phase == .searching || search.isOpening, perform: { workspace.invokeSearch(.cancel, input: .init(source: source)) }),
            .init(id: "search.clear", title: "content.search.action.clear", systemImage: "xmark",
                  perform: { workspace.invokeSearch(.clear, input: .init(source: source)) })
        ])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.search.results")
    }

}

struct CoreContentSearchHitRow: View {
    @Environment(\.locale) private var locale
    let hit: ContentSearchHit
    var identifier = "content.search.hit"
    let open: (ContentSearchLocation?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Button {
                open(hit.locations.first)
            } label: {
                HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                    Image(systemName: icon(hit.kind))
                    Text(hit.title ?? L10n.string("content.untitled", locale: locale)).font(DaybookType.body)
                    Spacer(minLength: DaybookSpacing.sm)
                }
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityIdentifier(identifier)
            if hit.locations != [.object] {
                Text(hit.preview).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .lineLimit(3).textSelection(.enabled)
                Menu {
                    ForEach(Array(hit.locations.enumerated()), id: \.offset) { index, location in
                        Button(locationTitle(location, index: index)) {
                            open(location)
                        }
                    }
                } label: {
                    Text(L10n.format("content.search.locations", locale: locale, hit.locations.count))
                }.menuStyle(.borderlessButton).font(DaybookType.caption)
            }
        }
        .padding(DaybookSpacing.sm).daybookSurface(.card)
    }

    private func icon(_ kind: ContentSearchObjectKind) -> String {
        switch kind {
        case .collection: "folder"
        case .task: "list.bullet"
        case .resource: "doc"
        case .record: "note.text"
        case .bookmark: "bookmark"
        case .tag: "tag"
        }
    }

    private func locationTitle(_ location: ContentSearchLocation, index: Int) -> String {
        let key: String
        switch location {
        case .object: key = "content.search.action.open"
        case .title: key = "content.search.location.title"
        case .notes: key = "content.search.location.notes"
        case .url: key = "bookmarks.url"
        case .body(let value):
            switch value.position {
            case .object: key = "content.search.location.body"
            case .block: key = "content.search.location.block"
            case .tableCell: key = "content.search.location.cell"
            }
        }
        return L10n.format("content.search.location.number", locale: locale, index + 1,
            L10n.string(String.LocalizationValue(key), locale: locale))
    }
}

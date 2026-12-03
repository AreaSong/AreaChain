import SwiftUI

/// 工作台「搜索与指令」页：基本用法、条件速查、常用精选与从 `ActionRegistry` 自动派生的全量动作目录。
struct SearchGuidePage: View {
    private enum Source {
        case legacy(SearchGuideHosts)
        case core(CoreCommandDiscovery)
    }

    private let source: Source
    @State private var expanded: Set<String> = []
    @Environment(\.locale) private var locale

    init(workspace: UnifiedSearchController?, menubar: UnifiedSearchController?) {
        source = .legacy(.init(workspace: workspace, menubar: menubar))
    }

    init(core: CoreCommandDiscovery) { source = .core(core) }

    var body: some View {
        DaybookPage(title: "tab.searchGuide", systemImage: WorkspaceTab.searchGuide.iconName, minWidth: 420, minHeight: 560) {
            Form {
                switch source {
                case .legacy(let hosts):
                    basicsSection(hosts)
                    conditionsSection
                    ForEach(SearchGuideFeatured.Group.allCases, id: \.self) { group in
                        Section(LocalizedStringKey(group.titleKey)) {
                            ForEach(SearchGuideFeatured.all.filter { $0.group == group }) { row in
                                SearchGuideFeaturedRow(row: row, hosts: hosts)
                            }
                        }
                    }
                    legacyCatalogSection(hosts)
                case .core(let discovery):
                    coreCatalogSection(discovery)
                }
            }
            .formStyle(.grouped)
            .daybookScroll()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityIdentifier("searchGuide.page")
    }

    private var catalogGroups: [ActionCatalogGroup] {
        StandardActionCatalog.bootstrapIfNeeded()
        return ActionRegistry.shared.exportedCatalogGroups()
    }

    private func basicsSection(_ hosts: SearchGuideHosts) -> some View {
        Section("searchGuide.basics.title") {
            if hosts.workspace == nil || hosts.menubar == nil {
                note("searchGuide.hostsUnavailable")
                    .accessibilityIdentifier("searchGuide.hostsUnavailable")
            }
            ForEach(SearchGuideSyntax.basics, id: \.self) { key in
                Text(LocalizedStringKey(key))
                    .font(DaybookType.body)
                    .foregroundStyle(DaybookPalette.text.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var conditionsSection: some View {
        Section("searchGuide.conditions.title") {
            ForEach(SearchGuideSyntax.conditions) { condition in
                HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
                    Group {
                        if let key = condition.tokenKey { Text(LocalizedStringKey(key)) } else { Text(verbatim: condition.token) }
                    }
                    .font(DaybookType.caption.monospaced())
                    .foregroundStyle(DaybookPalette.accent.base)
                    .frame(minWidth: 120, alignment: .leading)
                    Text(LocalizedStringKey(condition.key))
                        .font(DaybookType.caption)
                        .foregroundStyle(DaybookPalette.text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func legacyCatalogSection(_ hosts: SearchGuideHosts) -> some View {
        Section("searchGuide.catalog.title") {
            note("searchGuide.catalog.hint")
            ForEach(catalogGroups) { group in
                DisclosureGroup(isExpanded: binding(group.id.rawValue)) {
                    ForEach(group.actions, id: \.id) { item in
                        SearchGuideActionCatalogRow(item: item, hosts: hosts)
                    }
                } label: {
                    HStack(spacing: DaybookSpacing.xs) {
                        Text(verbatim: group.category.localizedTitle(for: locale))
                            .font(DaybookType.body.weight(.semibold))
                        Text(verbatim: "\(group.actions.count)")
                            .font(DaybookType.counter)
                            .foregroundStyle(DaybookPalette.text.tertiary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .accessibilityIdentifier("searchGuide.catalog." + group.id.rawValue)
            }
        }
    }

    private func coreCatalogSection(_ discovery: CoreCommandDiscovery) -> some View {
        let groups = Dictionary(grouping: CoreCommandCatalog.entries(registry: discovery.registry, locale: locale, input: "")) {
            $0.category
        }
        return Section("searchGuide.catalog.title") {
            note("searchGuide.core.hint")
            ForEach(ActionCategory.allCases.filter { groups[$0] != nil }, id: \.self) { category in
                let state = binding(category.rawValue)
                Button {
                    state.wrappedValue.toggle()
                } label: {
                    HStack(spacing: DaybookSpacing.xs) {
                        Image(systemName: state.wrappedValue ? "chevron.down" : "chevron.right").accessibilityHidden(true)
                        Text(verbatim: category.localizedTitle(for: locale)).font(DaybookType.body.weight(.semibold))
                    }
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityValue(Text(state.wrappedValue ? "filter.expanded" : "filter.collapsed"))
                .accessibilityIdentifier("searchGuide.catalog." + category.rawValue)
                if state.wrappedValue {
                    ForEach(groups[category] ?? []) { entry in
                        CoreSearchGuideRow(entry: entry, fill: discovery.prefill(entry, from: .guide))
                    }
                }
            }
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) },
                set: { open in if open { expanded.insert(id) } else { expanded.remove(id) } })
    }

    private func note(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(DaybookType.caption)
            .foregroundStyle(DaybookPalette.text.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CoreSearchGuideRow: View {
    let entry: CoreCommandHelpEntry
    let fill: (() -> Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text(verbatim: entry.title).font(DaybookType.body.weight(.semibold))
            Button {
                _ = fill?()
            } label: {
                Text(verbatim: entry.synopsis).font(DaybookType.caption.monospaced())
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .disabled(fill == nil)
            .help(Text("searchGuide.core.prefill"))
            .accessibilityIdentifier("searchGuide.command." + entry.id)
            if !entry.aliases.isEmpty {
                Text(verbatim: entry.aliases.joined(separator: " · "))
                    .font(DaybookType.caption.monospaced()).foregroundStyle(DaybookPalette.text.secondary)
            }
        }
    }
}

@MainActor
struct SearchGuideHosts {
    let workspace: UnifiedSearchController?
    let menubar: UnifiedSearchController?

    var blocksExamples: Bool { workspace?.hasUnsavedCommandWork ?? true }
}

private struct SearchGuideFeaturedRow: View {
    let row: SearchGuideFeatured
    let hosts: SearchGuideHosts
    @Environment(\.locale) private var locale

    private var descriptor: ActionMetadataDescriptor? {
        StandardActionCatalog.bootstrapIfNeeded()
        return ActionRegistry.shared.action(for: row.actionID)?.metadata
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
                Text(verbatim: descriptor?.localizedTitle(for: locale) ?? row.actionID.rawValue)
                    .font(DaybookType.body.weight(.semibold))
                    .foregroundStyle(DaybookPalette.text.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    guard !hosts.blocksExamples else { return }
                    hosts.workspace?.prefillExample(row.example)
                } label: {
                    Text(verbatim: row.example).font(DaybookType.caption.monospaced())
                }
                .buttonStyle(DaybookButtonStyle(.subtle))
                .disabled(hosts.blocksExamples)
                .help(Text("searchGuide.example.help"))
                .accessibilityLabel(Text("searchGuide.example.label") + Text(verbatim: " " + row.example))
                .accessibilityIdentifier("searchGuide.example." + row.id)
            }
            Text(LocalizedStringKey(row.summaryKey))
                .font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchGuide.featured." + row.id)
    }
}

private struct SearchGuideActionCatalogRow: View {
    let item: ActionMetadataDescriptor
    let hosts: SearchGuideHosts
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
            Text(verbatim: item.localizedTitle(for: locale))
                .font(DaybookType.body)
                .foregroundStyle(DaybookPalette.text.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                guard !hosts.blocksExamples else { return }
                hosts.workspace?.prefillExample("/\(item.primaryCommand) ")
            } label: {
                Text(verbatim: item.commandNames.prefix(2).map { "/\($0)" }.joined(separator: " · "))
                    .font(DaybookType.caption.monospaced())
            }
            .buttonStyle(DaybookButtonStyle(.subtle))
            .disabled(hosts.blocksExamples)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("searchGuide.action." + item.id.rawValue)
    }
}

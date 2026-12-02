import Domain
import SwiftUI

struct CoreTaskFilterBar: View {
    private enum MenuKind { case tags, priority, reminders }

    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    @State private var menu: MenuKind?

    var body: some View {
        if let source = workspace.taskFilterSource {
            let filter = workspace.tasks.taskFilters.value(for: source.lane)
            HStack(spacing: DaybookSpacing.sm) {
                if let tags = workspace.tags { tagDropdown(tags, filter: filter, source: source) }
                priorityDropdown(filter, source: source)
                reminderDropdown(filter, source: source)
                if filter.isActive {
                    Button("filter.all") { workspace.invokeTaskFilter(.init(), source: source) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                        .accessibilityLabel("core.task.filter.clear")
                        .accessibilityIdentifier("core.task.filter.clear")
                }
            }
        }
    }

    private func tagDropdown(_ tags: CoreTagsSession, filter: TaskListFilter, source: CorePlanBrowseSource) -> some View {
        let untagged = option("untagged", label("filter.tag.none"), selected: filter.tags == .untagged) {
            apply(filter, \.tags, .untagged, source)
        }
        var entries = [untagged] + tags.activeCatalog.map { tag in
            let value = TaskListFilter.Tags.direct(tag.reference.object)
            return option(tag.reference.object.object.rawValue.uuidString, tag.name, selected: filter.tags == value) {
                apply(filter, \.tags, value, source)
            }
        }
        if let next = tags.nextActiveTag {
            entries.append(option("more", label("core.task.more"), selected: false) { workspace.moreTaskFilterTags(source, cursor: next) })
        }
        var title = label("filter.tag")
        switch filter.tags {
        case .any: break
        case .untagged: title = label("filter.tag.none")
        case .direct(let object):
            title = tags.activeCatalog.first { $0.reference.object == object }?.name ??
                workspace.tasks.taskFilters.selectedTagName(for: source.lane) ?? label("filter.tag")
        }
        return BoardFilterDropdownButton(icon: "tag", title: title, active: filter.tags != .any,
            isExpanded: expanded(.tags), allOption: option("all", label("filter.all"), selected: filter.tags == .any) {
                apply(filter, \.tags, .any, source)
            }, items: entries)
            .onChange(of: menu) { _, value in
                if value == .tags, tags.activeCatalog.isEmpty { try? tags.loadActiveCatalog() }
            }
    }

    private func priorityDropdown(_ filter: TaskListFilter, source: CorePlanBrowseSource) -> some View {
        let items = TaskListFilter.Priority.allCases.filter { $0 != .all }.map { value in
            option(value.rawValue, priorityName(value), selected: filter.priority == value) {
                apply(filter, \.priority, value, source)
            }
        }
        return BoardFilterDropdownButton(icon: "flag", title: priorityName(filter.priority), active: filter.priority != .all,
            isExpanded: expanded(.priority), allOption: option("all", label("filter.all"), selected: filter.priority == .all) {
                apply(filter, \.priority, .all, source)
            }, items: items)
    }

    private func reminderDropdown(_ filter: TaskListFilter, source: CorePlanBrowseSource) -> some View {
        let items = TaskListFilter.Reminders.allCases.filter { $0 != .all }.map { value in
            option(value.rawValue, label("filter.reminder." + value.rawValue), selected: filter.reminders == value) {
                apply(filter, \.reminders, value, source)
            }
        }
        let title = label(filter.reminders == .all ? "filter.reminder" : "filter.reminder." + filter.reminders.rawValue)
        return BoardFilterDropdownButton(icon: "bell", title: title, active: filter.reminders != .all,
            isExpanded: expanded(.reminders), allOption: option("all", label("filter.all"), selected: filter.reminders == .all) {
                apply(filter, \.reminders, .all, source)
            }, items: items)
    }

    private func expanded(_ candidate: MenuKind) -> Binding<Bool> {
        .init(get: { menu == candidate }, set: { visible in if visible { menu = candidate } else if menu == candidate { menu = nil } })
    }

    private func label(_ key: String) -> String { L10n.string(.init(key), locale: locale) }

    private func priorityName(_ value: TaskListFilter.Priority) -> String {
        switch value {
        case .all: label("filter.priority")
        case .highPriorityOnly: label("filter.priority.high")
        default: label("filter.priority." + value.rawValue)
        }
    }

    private func option(_ id: String, _ title: String, selected: Bool, action: @escaping () -> Void) -> FilterDropdownOption {
        .init(id: id, title: title, isSelected: selected, action: action)
    }

    private func apply<Value>(_ original: TaskListFilter, _ path: WritableKeyPath<TaskListFilter, Value>, _ value: Value,
                              _ source: CorePlanBrowseSource) {
        var filter = original
        filter[keyPath: path] = value
        workspace.invokeTaskFilter(filter, source: source)
    }
}

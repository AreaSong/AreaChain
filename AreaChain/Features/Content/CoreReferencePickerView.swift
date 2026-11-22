import ApplicationCore
import CoreContracts
import SwiftUI

/// 候选只投影已经载入的真实对象；分页与选择仍交会话，不把某次执行当作事项正文身份。
struct CoreReferencePickerView: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    private var importsCSV: Bool { workspace.referencePicker?.tableImport != nil }

    var body: some View {
        DaybookPage(title: importsCSV ? "content.table.csv.chooseSource" : "content.reference.choose", systemImage: importsCSV ? "tablecells" : "link") {
            Text("content.reference.loadedOnly")
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: workspace.tasks.feedbackText(locale: locale))
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("content.reference.feedback")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    if importsCSV { resources }
                    else {
                        records
                        DaybookDivider()
                        tasks
                        if workspace.resources != nil { DaybookDivider(); resources }
                        if workspace.bookmarks != nil { DaybookDivider(); bookmarks }
                    }
                }
            }
            HStack {
                Spacer()
                Button("alert.cancel") { workspace.referencePicker = nil }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
        .accessibilityIdentifier("content.reference.picker")
        .onAppear {
            if importsCSV { workspace.invokeResource(.refresh); return }
            if workspace.records.listDay != nil {
                workspace.invokeRecord(.refresh, input: .init(listScope: .references))
            }
            if workspace.tasks.planDayQuery != nil {
                workspace.tasks.invoke(.refresh, input: .init(listScope: .references))
            }
            if workspace.bookmarks != nil { _ = workspace.invokeBookmark(.refresh, input: .init(references: true)) }
        }
    }

    private var records: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                DaybookSectionHeader(title: "records.list", icon: "note.text", count: workspace.records.items.count)
                Spacer()
                Button("core.task.refresh") { workspace.invokeRecord(.refresh, input: .init(listScope: .references)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            if workspace.records.items.isEmpty {
                DaybookEmptyState(title: "records.list.empty", compact: true, alignment: .leading)
            }
            ForEach(workspace.records.items, id: \.metadata.reference.object) { item in
                candidate(item.metadata.reference.object, title: CoreRecordSession.displayTitle(item),
                    subtitle: CoreRecordDates.key(item.metadata.day), icon: "note.text")
            }
            if workspace.records.next != nil {
                Button("core.task.more") { workspace.invokeRecord(.more, input: .init(listScope: .references)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
    }

    private var tasks: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                DaybookSectionHeader(title: "tab.allItems", icon: "list.bullet", count: taskCandidates.count)
                Spacer()
                Button("core.task.refresh") { workspace.tasks.invoke(.refresh, input: .init(listScope: .references)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            if taskCandidates.isEmpty {
                DaybookEmptyState(title: "content.reference.tasks.empty", compact: true, alignment: .leading)
            }
            ForEach(taskCandidates, id: \.definition.reference.object) { item in
                candidate(item.definition.reference.object, title: item.definition.title, subtitle: nil, icon: "list.bullet")
            }
            if workspace.tasks.next != nil {
                Button("core.task.more") { workspace.tasks.invoke(.more, input: .init(listScope: .references)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
    }

    @ViewBuilder private var resources: some View {
        if let resources = workspace.resources {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                HStack {
                    DaybookSectionHeader(title: "resources.list", icon: "doc", count: resources.items.count)
                    Spacer()
                    Button("core.task.refresh") { workspace.invokeResource(.refresh) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
                if resources.items.isEmpty { DaybookEmptyState(title: "resources.empty", compact: true, alignment: .leading) }
                ForEach(resources.items, id: \.metadata.reference.object) { item in
                    candidate(item.metadata.reference.object, title: item.metadata.name, subtitle: item.content.filename, icon: "doc")
                }
                if resources.next != nil {
                    Button("core.task.more") { workspace.invokeResource(.more) }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
            }
        }
    }

    private var taskCandidates: [TaskAggregateSnapshot] {
        var seen = Set<ObjectRef>()
        return workspace.tasks.items.filter { seen.insert($0.definition.reference.object).inserted }
    }

    @ViewBuilder private var bookmarks: some View {
        if let bookmarks = workspace.bookmarks {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                DaybookSectionHeader(title: "bookmarks.title", icon: "bookmark", count: bookmarks.referenceItems.count)
                ForEach(bookmarks.referenceItems, id: \.reference.object) { value in
                    candidate(value.reference.object, title: value.displayTitle, subtitle: nil,
                        icon: "bookmark", currentOnly: workspace.bookmarks?.archive == nil)
                }
                if bookmarks.referenceNext != nil {
                    Button("core.task.more") { _ = workspace.invokeBookmark(.more, input: .init(references: true)) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
            }
        }
    }

    private func candidate(_ object: ObjectRef, title: String, subtitle: String?, icon: String, currentOnly: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                Image(systemName: icon).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text(title).font(DaybookType.body).lineLimit(2)
                    if let subtitle {
                        Text(subtitle).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    }
                }
                Spacer(minLength: DaybookSpacing.sm)
            }
            HStack(spacing: DaybookSpacing.sm) {
                if importsCSV {
                    Button("content.table.csv.import") { workspace.chooseReference(object, fixed: true) }
                        .accessibilityIdentifier("content.table.csv.source." + object.object.rawValue.uuidString)
                } else {
                    Button("content.reference.current") { workspace.chooseReference(object, fixed: false) }
                        .accessibilityIdentifier("content.reference.current." + object.object.rawValue.uuidString)
                    if !currentOnly { Button("content.reference.fixed") { workspace.chooseReference(object, fixed: true) } }
                }
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
        .padding(DaybookSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .daybookSurface(.card)
    }
}

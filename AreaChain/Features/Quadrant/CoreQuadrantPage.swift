import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreQuadrantPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    @Environment(AppPreferences.self) private var preferences
    @State private var preview: QuadrantFloatingPreview?
    @State private var previewHoverID: AnyHashable?
    @State private var dragMount: UUID?
    private var lane: CorePlanBrowseSession { workspace.tasks.quadrant }

    var body: some View {
        let source = workspace.quadrantSource
        let rows = lane.dayRows()
        let grouped = Dictionary(grouping: rows.scheduled, by: \.quadrantSlot)
        let references = QuadrantSlot.allCases.flatMap { (grouped[$0] ?? []).map(\.reference) } + rows.unresolved.map(\.reference)
        DaybookPage(minWidth: 0, minHeight: 0, fullWidth: true) {
            if let context = lane.context {
                period(context, source: source)
                CoreTaskFilterBar(workspace: workspace)
                Text("core.quadrant.definitionPriority").font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
                feedback(source: source)
                if lane.isComplete, references.isEmpty, lane.range?.filter.isActive == true {
                    DaybookEmptyState(title: "core.task.filter.empty", compact: true, alignment: .leading)
                }
                GeometryReader { size in
                    grid(grouped, height: max(0, (size.size.height - DaybookSpacing.sm) / 2), source: source)
                }
                if !rows.unresolved.isEmpty { unresolved(rows.unresolved, source: source) }
            } else {
                Text("core.calendar.loading").font(DaybookType.caption)
            }
        }
        .workspaceHeader(actions: [
            .init(id: "quadrant.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") {
                act(.refresh, .init(source: source))
            }
        ])
        .onAppear { dragMount = UUID(); loadIfNeeded() }
        .onDisappear {
            if let dragMount { workspace.retireQuadrantDrag(mount: dragMount) }
            dragMount = nil
        }
        .onChange(of: workspace.tasks.documentPortGeneration) { _, _ in loadIfNeeded() }
        .onChange(of: source) { _, _ in preview = nil; previewHoverID = nil }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in lane.refreshToday() }
        .quadrantKeys(ids: references, focusedID: Binding(get: { lane.occurrence }, set: { selected in
            if let row = selected.flatMap(lane.item) { act(.select, .init(item: row, source: source)) }
            else if selected == nil { act(.clearSelection, .init(source: source)) }
        }), onToggle: { act(.complete, .init(source: source)) }, onInspect: { act(.open, .init(source: source)) }, requiresHost: true)
        .accessibilityIdentifier("core.quadrant.page")
    }

    private func period(_ context: CorePlanBrowseSession.Context, source: CorePlanBrowseSource) -> some View {
        let day = CoreRecordDates.key(context.day)
        return DaybookPeriodBar(title: CorePlanDateLabel.text(day, template: "yMMMdEEE", locale: locale) + " · " + context.zone.identifier,
            onPrev: { act(.previous, .init(source: source)) }, onNext: { act(.next, .init(source: source)) },
            onToday: context.day == lane.today ? nil : { act(.today, .init(source: source)) },
            prevLabel: "core.quadrant.previous", nextLabel: "core.quadrant.next")
            .accessibilityIdentifier("core.quadrant.day")
    }

    @ViewBuilder private func feedback(source: CorePlanBrowseSource) -> some View {
        if let error = lane.messageKey {
            Text(LocalizedStringKey(error)).font(DaybookType.caption).accessibilityIdentifier("core.quadrant.status")
        } else if !lane.isComplete {
            HStack {
                Text(lane.hasCurrentRead ? "core.calendar.loading" : "core.task.recurrence.incomplete")
                    .font(DaybookType.caption).accessibilityIdentifier("core.quadrant.status")
                if lane.canExtend {
                    Button("core.task.more") { act(.more, .init(source: source)) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.quadrant.more")
                }
            }
        }
        if !["core.tasks.ready", "core.calendar.ready"].contains(workspace.tasks.messageKey),
           workspace.tasks.messageKey != lane.messageKey {
            Text(verbatim: workspace.tasks.feedbackText(locale: locale))
                .font(DaybookType.caption).accessibilityIdentifier("core.quadrant.action-feedback")
        }
    }

    private func grid(_ grouped: [QuadrantSlot: [TaskRecurrencePlanItem]], height: CGFloat, source: CorePlanBrowseSource) -> some View {
        QuadrantTileGrid(preview: preview, onCopy: nil, onHover: { previewHoverID = $0 ? preview?.id : nil }) { slot in
            CoreQuadrantCell(slot: slot, rows: grouped[slot] ?? [], height: height, complete: lane.isComplete, workspace: workspace,
                source: source, mount: dragMount, previewLink: .init(preview: $preview, hoverID: $previewHoverID),
                truncation: preferences.contentTruncation.textTruncation)
        }
    }

    private func unresolved(_ rows: [TaskRecurrencePlanItem], source: CorePlanBrowseSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
            ScrollView {
                ForEach(rows, id: \.reference) { row in
                    HStack {
                        Button { act(.open, .init(item: row, source: source)) } label: { Text(verbatim: row.definition.title) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                        Text(verbatim: CoreTaskTimingDisplay.plan(row.plan, locale: locale) ?? "")
                            .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        CoreTaskStateControls(session: workspace.tasks, item: row, inRange: true,
                            navigation: workspace.navigation, browseSource: source)
                    }
                }
            }
            .daybookScroll().frame(maxHeight: 80)
        }
    }

    private func loadIfNeeded() {
        if lane.range == nil, !lane.hasCurrentRead, lane.messageKey == nil { act(.refresh) }
    }

    private func act(_ operation: CoreQuadrantOperation, _ input: CoreQuadrantInput = .init()) {
        workspace.invokeQuadrant(operation, input: input)
    }
}

private struct CoreQuadrantCell: View {
    let slot: QuadrantSlot
    let rows: [TaskRecurrencePlanItem]
    let height: CGFloat
    let complete: Bool
    let workspace: CoreWorkspaceSession
    let source: CorePlanBrowseSource
    let mount: UUID?
    let previewLink: QuadrantPreviewLink
    let truncation: Text.TruncationMode
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            QuadrantCellHeader(slot: slot)
            if rows.isEmpty, complete {
                DaybookEmptyState(title: "quadrant.empty", compact: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                            ForEach(rows, id: \.reference) { row in card(row).id(row.reference) }
                        }
                    }
                    .daybookScroll()
                    .onChange(of: workspace.tasks.quadrant.occurrence) { _, selected in
                        if let selected, rows.contains(where: { $0.reference == selected }) { proxy.scrollTo(selected) }
                    }
                }
            }
        }
        .padding(DaybookSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .topLeading)
        .daybookSurface(.card, isHovered: targeted, isSelected: targeted)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quadrant.cell.\(slot.rawValue)")
        .onDrop(of: [CoreQuadrantDrag.type.identifier], isTargeted: $targeted) { providers in
            guard let mount else { return false }
            return workspace.receiveQuadrantDrop(providers, priority: slot.priority, source: source, mount: mount)
        }
    }

    private func card(_ row: TaskRecurrencePlanItem) -> some View {
        HStack(spacing: DaybookSpacing.xs) {
            QuadrantChip(id: row.reference, title: row.definition.title, repeats: row.definition.kind == .repeating,
                truncation: truncation, isFocused: workspace.tasks.quadrant.occurrence == row.reference, previewLink: previewLink,
                onToggle: { workspace.invokeQuadrant(.complete, input: .init(item: row, source: source)) },
                onInspect: { workspace.invokeQuadrant(.open, input: .init(item: row, source: source)) })
            CoreQuadrantDragHandle(begin: {
                mount.flatMap { workspace.beginQuadrantDrag(row, source: source, mount: $0) }
            }, end: workspace.endQuadrantDrag)
                .frame(width: DaybookSpacing.lg, height: DaybookSpacing.lg)
            Menu {
                ForEach(QuadrantSlot.allCases) { slot in
                    Button(LocalizedStringKey(slot.titleKeyName)) {
                        workspace.invokeQuadrant(.move, input: .init(item: row, priority: slot.priority, source: source))
                    }
                    .disabled(slot == row.quadrantSlot)
                }
            } label: {
                Image(systemName: "ellipsis").daybookMenuLabel(size: .regular)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("core.quadrant.move")
            .accessibilityIdentifier("core.quadrant.move-row")
        }
    }
}

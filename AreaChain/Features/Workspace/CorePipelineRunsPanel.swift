import ApplicationCore
import SwiftUI

struct CorePipelineRunsPanel: View {
    let workspace: CoreWorkspaceSession
    let journal: CorePipelineJournal

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                Text("core.pipeline.runs").font(DaybookType.body.weight(.semibold))
                Spacer()
                DaybookIconButton(systemName: "xmark", label: "core.pipeline.close", size: .inline) {
                    guard workspace.pipeline.journal === journal else { return }
                    workspace.invokePipelineControl(.close)
                }
            }
            if journal.runs.isEmpty { Text("core.pipeline.empty").font(DaybookType.caption) }
            else { rows }
            if let selected = journal.selected {
                runActions(selected.summary)
            }
        }
        .padding(DaybookSpacing.page)
        .frame(width: DaybookMetrics.Window.popoverWidth, alignment: .leading)
        .background(DaybookPalette.fill.surface, in: RoundedRectangle(cornerRadius: DaybookRadius.panel))
        .daybookElevation(.panel)
        .accessibilityIdentifier("core.pipeline.panel")
    }

    private var rows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                ForEach(journal.runs) { run in
                    let ticket = journal.ticket(run)
                    Button {
                        workspace.invokePipelineControl(.select, run: run.id, ticket: ticket)
                    } label: {
                        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                            Text(verbatim: run.source).font(DaybookType.body).lineLimit(2)
                            Text(LocalizedStringKey("core.pipeline.phase." + run.phase.rawValue))
                                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        }
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
                if journal.hasEarlierRuns, let last = journal.runs.last {
                    Button("core.pipeline.earlier") {
                        guard workspace.pipeline.journal === journal else { return }
                        workspace.invokePipelineControl(.runs, before: last.ordinal)
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
            }
        }.frame(maxHeight: DaybookMetrics.Window.popoverMaxHeight)
    }

    private func runActions(_ run: PipelineRunSummary) -> some View {
        HStack(spacing: DaybookSpacing.sm) {
            if journal.unresolved == run.id {
                control(.resolve, run: run)
                control(.retry, run: run)
            } else if run.phase == .waiting || run.phase == .paused {
                if workspace.pipeline.phase == .running { control(.pause, run: run) }
                else { control(.resume, run: run) }
                control(.cancel, run: run)
            }
        }
    }

    private func control(_ operation: CorePipelineControlOperation, run: PipelineRunSummary) -> some View {
        let ticket = journal.ticket(run)
        return Button(LocalizedStringKey("core." + operation.rawValue)) {
            workspace.invokePipelineControl(operation, run: run.id, ticket: ticket)
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityIdentifier(operation.rawValue)
    }
}

extension View {
    func pipelineRunsPresentation(_ workspace: CoreWorkspaceSession?) -> some View {
        overlay(alignment: .topTrailing) {
            if let workspace, let journal = workspace.pipeline.journal, journal.isPresented {
                CorePipelineRunsPanel(workspace: workspace, journal: journal)
                    .padding(.top, DaybookMetrics.controlHeight + DaybookSpacing.page)
                    .padding(.trailing, DaybookSpacing.page)
            }
        }
    }
}

extension CoreWorkspaceSession {
    func pipelineHeader(_ content: WorkspaceHeaderContent) -> WorkspaceHeaderContent {
        guard let journal = pipeline.journal else { return content }
        let action = WorkspaceHeaderAction(id: "core.pipeline.runs", title: "core.pipeline.runs", systemImage: "list.bullet",
            isEnabled: pipeline.work == nil, overflowOnly: true) { [weak self, weak journal] in
                guard let self, let journal, self.pipeline.journal === journal else { return }
                self.invokePipelineControl(.runs)
            }
        return .init(actions: content.actions + [action], status: content.status)
    }
}

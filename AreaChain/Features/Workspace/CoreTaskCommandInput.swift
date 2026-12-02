import AppKit
import CoreContracts
import SwiftUI

struct CoreTaskCommandInput: View {
    @Environment(\.locale) private var locale
    @Bindable private var buffer: CoreCommandBuffer
    private let registry: ActionRegistry
    private let minimumWidth: CGFloat
    private let placeholder: String.LocalizationValue
    private let submit: () -> Void
    private var workspace: CoreWorkspaceSession?
    private let isLibraryControl: Bool
    @State private var focused = false
    @State private var showsLocalHelp = false
    @State private var showsSearchFilters = false

    init(session: CoreTaskSession, minimumWidth: CGFloat, workspace: CoreWorkspaceSession? = nil) {
        buffer = session.commandBuffer
        registry = session.registry
        self.minimumWidth = minimumWidth; self.workspace = workspace
        placeholder = workspace == nil ? "core.tasks.search" : "content.search.currentList"
        submit = { _ = session.submitCommand() }
        isLibraryControl = false
    }

    init(library: OrdinaryLibraryWorkspaceSession, minimumWidth: CGFloat) {
        buffer = library.commandBuffer
        registry = library.registry
        self.minimumWidth = minimumWidth
        placeholder = "library.command"
        submit = { _ = library.submit() }
        isLibraryControl = true
    }

    var body: some View {
        let port = workspace?.tasks.documentPortGeneration
        let mountsSearch = workspace != nil || isLibraryControl
        DaybookInputShell(kind: .search, focused: focused, leading: {
            Image(systemName: "magnifyingglass").foregroundStyle(DaybookPalette.text.secondary)
        }, field: {
            DaybookTextField(text: $buffer.text, placeholder: L10n.string(placeholder, locale: locale), focus: $focused,
                onSubmit: submit, allowsShiftNewline: false,
                commandSelectionStamp: mountsSearch ? { buffer.capture(buffer.text).generation } : nil,
                onNativeMount: mountsSearch ? { mount($0, port: port) } : nil)
        }, trailing: {
            if let workspace, let run = workspace.pipeline.runID {
                switch workspace.pipeline.phase {
                case .running:
                    if workspace.pipeline.journal?.currentTicket(run) != nil {
                        pipelineButton(.pause, symbol: "pause.circle", label: "core.pipeline.pause", run: run, workspace: workspace)
                    }
                    pipelineButton(.cancel, symbol: "stop.circle", label: "core.pipeline.cancel", run: run, workspace: workspace)
                case .unknown:
                    pipelineButton(.resolve, symbol: "checkmark.circle", label: "core.pipeline.resolve", run: run, workspace: workspace)
                    pipelineButton(.retry, symbol: "arrow.clockwise", label: "core.pipeline.retry", run: run, workspace: workspace)
                case .paused:
                    pipelineButton(.resume, symbol: "play.circle", label: "core.pipeline.resume", run: run, workspace: workspace)
                default: EmptyView()
                }
            }
            if workspace != nil || isLibraryControl {
                DaybookIconButton(systemName: "questionmark.circle", label: "content.command.help", size: .inline) {
                    help.wrappedValue = true
                }
            }
            if let workspace, workspace.search != nil {
                DaybookIconButton(systemName: "line.3.horizontal.decrease.circle", label: "content.search.filters", size: .inline) {
                    showsSearchFilters = true
                }.accessibilityIdentifier("content.search.filters.open")
            }
        })
        .frame(minWidth: minimumWidth)
        .onAppear { workspace?.updateSearchLocale(locale.identifier) }
        .onChange(of: locale.identifier) { workspace?.updateSearchLocale(locale.identifier) }
        .popover(isPresented: $showsSearchFilters, arrowEdge: .bottom) {
            if let workspace {
                CoreSearchFilterControls(workspace: workspace, isPresented: $showsSearchFilters)
                    .environment(\.locale, locale)
            }
        }
        .popover(isPresented: help, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text("content.command.help").font(DaybookType.caption)
                    ForEach(CoreCommandCatalog.entries(registry: registry, locale: locale, input: buffer.text)) { entry in
                        Button {
                            buffer.text = entry.prefix + " "
                            help.wrappedValue = false
                        } label: {
                            Text(entry.synopsis).font(DaybookType.caption).multilineTextAlignment(.leading)
                        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    }
                }.padding(DaybookSpacing.md)
            }.frame(width: minimumWidth * 2, height: DaybookMetrics.inputHeight * 8)
        }
    }

    private func mount(_ field: DaybookAppKitTextField, port: UUID?) {
        guard let window = field.window as? WorkspacePanelWindow else { return }
        let context = CoreSearchFocusContext(registry: registry, buffer: buffer, port: port)
        let filters = $showsSearchFilters, localHelp = $showsLocalHelp
        window.coreSearchFocusField = CoreSearchFocusField(field, context: context) { [weak workspace] in
            filters.wrappedValue = false
            if let workspace {
                workspace.showsCommandHelp = false
                workspace.navigation.pageHelp.clear()
            } else { localHelp.wrappedValue = false }
        }
    }

    private func pipelineButton(_ operation: CorePipelineControlOperation, symbol: String, label: LocalizedStringKey,
                                run: InvocationID, workspace: CoreWorkspaceSession) -> some View {
        let ticket = workspace.pipeline.journal?.currentTicket(run)
        return DaybookIconButton(systemName: symbol, label: label, size: .inline) {
            workspace.invokePipelineControl(operation, run: run, ticket: ticket)
        }
            .accessibilityIdentifier(operation.rawValue)
    }

    private var help: Binding<Bool> {
        if let workspace {
            return Binding(get: { workspace.showsCommandHelp }, set: { workspace.showsCommandHelp = $0 })
        }
        return $showsLocalHelp
    }
}

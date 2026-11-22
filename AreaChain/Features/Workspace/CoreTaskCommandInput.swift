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
        DaybookInputShell(kind: .search, focused: focused, leading: {
            Image(systemName: "magnifyingglass").foregroundStyle(DaybookPalette.text.secondary)
        }, field: {
            DaybookTextField(text: $buffer.text, placeholder: L10n.string(placeholder, locale: locale), focus: $focused,
                onSubmit: submit, allowsShiftNewline: false)
        }, trailing: {
            if workspace != nil || isLibraryControl {
                DaybookIconButton(systemName: "questionmark.circle", label: "content.command.help", size: .inline) {
                    help.wrappedValue = true
                }
            }
        })
        .frame(minWidth: minimumWidth)
        .onAppear { workspace?.updateSearchLocale(locale.identifier) }
        .onChange(of: locale.identifier) { workspace?.updateSearchLocale(locale.identifier) }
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

    private var help: Binding<Bool> {
        if let workspace {
            return Binding(get: { workspace.showsCommandHelp }, set: { workspace.showsCommandHelp = $0 })
        }
        return $showsLocalHelp
    }
}

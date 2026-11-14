import ApplicationCore
import CoreContracts
import SwiftUI

struct CoreCapturePanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var capture: CoreCaptureWorkspace
    @Environment(\.locale) private var locale
    @State private var nameFocused = false
    @State private var autocomplete = SyntaxAutocompleteState()
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookSectionHeader(title: "capture.title", icon: "camera")
            Text(capture.hasOwnWindowSource ? "capture.scope.own-window" : "capture.synthetic")
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            ViewThatFits(in: .horizontal) {
                HStack { targetButtons }
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) { targetButtons }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            DaybookInputShell(kind: .composer, focused: nameFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: $capture.name, placeholder: L10n.string("resources.name", locale: locale),
                    focus: $nameFocused, autocomplete: autocomplete,
                    availableTags: [], onSubmit: { workspace.invokeCapture(.save) },
                    onCommandReturn: { workspace.invokeCapture(.save) }, allowsShiftNewline: false)
                    .accessibilityLabel(Text("resources.name")).accessibilityIdentifier("capture.name")
            }, trailing: { EmptyView() })
            Text(LocalizedStringKey(capture.messageKey)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .accessibilityIdentifier("capture.feedback")
            ForEach(capture.session.captures.values.filter { capture.session.published[$0.request.id] == nil }
                .sorted { $0.request.id.uuidString < $1.request.id.uuidString }, id: \.request.id) { batch in
                captured(batch)
            }
            HStack {
                Text("capture.imports").font(DaybookType.caption)
                Button("capture.action.list") { workspace.invokeCapture(.list) }.disabled(capture.isBusy)
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            ForEach(capture.journals, id: \.reference) { journal in journalRow(journal) }
            if capture.next != nil {
                let generation = capture.listGeneration
                Button("capture.action.more") { workspace.invokeCapture(.more, input: .init(listGeneration: generation)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(capture.isBusy)
            }
        }.padding(DaybookSpacing.sm).frame(maxWidth: .infinity, alignment: .leading).daybookSurface(.card)
            .accessibilityElement(children: .contain).accessibilityIdentifier("capture.panel")
            .task { workspace.invokeCapture(.list) }
    }
    private var targetButtons: some View {
        Group {
            ForEach(capture.targets.indices, id: \.self) { index in
                let target = capture.targets[index]
                Button { workspace.invokeCapture(operation(target), input: .init(target: target)) } label: {
                    Text(LocalizedStringKey("capture.action." + target.mode.rawValue))
                    Text(targetFacts(target)).fixedSize()
                }.disabled(capture.isBusy)
            }
            if capture.hasOwnWindowSource {
                Button("capture.action.own-window") { workspace.invokeCapture(.ownWindow) }.disabled(capture.isBusy)
            }
            let activeCapture = capture.cancelIdentity
            Button("capture.action.cancel") { workspace.invokeCapture(.cancel, input: .init(capture: activeCapture)) }
                .disabled(!capture.canCancel)
        }
    }
    private func targetFacts(_ target: CoreCaptureTarget) -> String {
        switch target {
        case .display(let value): String(value.id)
        case .window(let value): String(value.id)
        case .region(let rect, _): [rect.minX, rect.minY, rect.width, rect.height].map { String(Double($0)) }.joined(separator: ",")
        }
    }
    private func operation(_ target: CoreCaptureTarget) -> CoreCaptureOperation {
        switch target {
        case .display: .display
        case .window: .window
        case .region: .region
        }
    }
    private func captured(_ batch: CoreCapturedBatch) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(batch.request.id.uuidString).font(DaybookType.caption).textSelection(.enabled)
            ForEach(batch.frames, id: \.id) { frame in
                Image(decorative: frame.image, scale: 1).resizable().scaledToFit().frame(maxHeight: 180)
            }
            HStack {
                Button("capture.action.save") { workspace.invokeCapture(.save, input: .init(capture: batch.request.id)) }
                Button("capture.action.discard") { workspace.invokeCapture(.discard, input: .init(capture: batch.request.id)) }
                    .disabled(!capture.canDiscard(batch.request.id))
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(capture.isBusy)
        }
    }
    @ViewBuilder private func journalRow(_ journal: CapturedImportSnapshot) -> some View {
        if case .create(let resource) = journal.request.mutation {
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Text(resource.metadata.name).font(DaybookType.body)
                Text(journal.reference.invocation.rawValue.uuidString + " / " + journal.reference.request.rawValue.uuidString)
                    .font(DaybookType.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text(LocalizedStringKey(status(journal))).font(DaybookType.caption)
                HStack {
                    Button("capture.action.resolve") { workspace.invokeCapture(.resolve, input: .init(request: journal.reference)) }
                    Button("capture.action.retry") { workspace.invokeCapture(.retry, input: .init(request: journal.reference)) }
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(capture.isBusy)
            }.accessibilityElement(children: .contain).accessibilityIdentifier("capture.import." + journal.reference.request.rawValue.uuidString)
        }
    }
    private func status(_ journal: CapturedImportSnapshot) -> String {
        switch journal.publication {
        case .committed?, .alreadyCommitted?, .noChange?: "capture.saved"
        case .rejected?: "capture.failed"
        case .indeterminate?: "capture.uncertain"
        case nil: "capture.unverified"
        }
    }
}

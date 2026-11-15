import ApplicationCore
import CoreContracts
import SwiftUI

struct CoreClipboardRichPanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var rich: CoreClipboardRichSession
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookDivider()
            HStack { Text("clipboard.rich.title").font(DaybookType.title); Spacer(); action(.list) }
            Text(LocalizedStringKey(rich.messageKey)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            ForEach(rich.rows, id: \.proposal.reference) { row in
                CoreClipboardRichRow(workspace: workspace, rich: rich, row: row)
            }
            ForEach(rich.pending.keys.filter { ref in !rich.rows.contains { $0.proposal.reference == ref } }
                .sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString }, id: \.self) { ref in
                VStack(alignment: .leading) {
                    Text("clipboard.rich.uncertain").font(DaybookType.caption)
                    HStack { action(.resolve, ref: ref); action(.retry, ref: ref) }
                }
            }
            if rich.next != nil { action(.more) }
        }.disabled(workspace.clipboard?.isBusy == true).accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.rich.panel")
    }
    private func action(_ operation: CoreClipboardRichOperation, ref: CommitRequestRef? = nil) -> some View {
        Button(LocalizedStringKey("clipboard.rich.action." + operation.rawValue)) { workspace.invokeRich(operation, input: .init(request: ref)) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(operation.id)
    }
}

private struct CoreClipboardRichRow: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var rich: CoreClipboardRichSession
    let row: ClipboardRichSnapshot
    @Environment(\.locale) private var locale
    @State private var preview = false
    private var ref: CommitRequestRef { row.proposal.reference }
    private var selected: Set<String> { row.acceptedLossIDs ?? rich.selections[ref] ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(row.proposal.record.metadata.title ?? "").font(DaybookType.body).textSelection(.enabled)
            Text(ref.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text(ref.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text("clipboard.rich.originalPreserved").font(DaybookType.caption)
            ForEach(Array(row.proposal.result.issues.enumerated()), id: \.element.id) { index, issue in
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Toggle(isOn: Binding(get: { selected.contains(issue.id) }, set: { enabled in
                        var ids = selected
                        if enabled { ids.insert(issue.id) } else { ids.remove(issue.id) }
                        rich.selections[ref] = ids
                    })) {
                        let key = CoreClipboardRichRTFLoss.localizationKey(issue) ?? "clipboard.rich.issue." + issue.kind.rawValue
                        Text(verbatim: "\(index + 1). " + L10n.string(String.LocalizationValue(key), locale: locale))
                    }.disabled(issue.blocking || row.acceptedLossIDs != nil).accessibilityIdentifier("clipboard.rich.loss." + issue.id)
                    Text(issue.id).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary).textSelection(.enabled)
                }
            }
            DisclosureGroup("clipboard.rich.preview", isExpanded: $preview) {
                CoreClipboardRichPreview(workspace: workspace, proposal: row.proposal)
            }
            ViewThatFits(in: .horizontal) {
                HStack { recoveryActions }
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) { recoveryActions }
            }
            if !rich.verified.contains(ref) { Text("clipboard.rich.unverified").font(DaybookType.caption) }
        }
    }
    @ViewBuilder private var recoveryActions: some View {
        if row.acceptedLossIDs == nil {
            action(.accept).disabled(row.proposal.isBlocked || selected != row.proposal.lossIDs)
        }
        action(.resolve); action(.retry)
        action(.open).disabled(!rich.verified.contains(ref))
    }
    private func action(_ operation: CoreClipboardRichOperation) -> some View {
        Button(LocalizedStringKey("clipboard.rich.action." + operation.rawValue)) {
            workspace.invokeRich(operation, input: .init(request: ref, losses: selected))
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(operation.id)
    }
}
private struct CoreClipboardRichPreview: View {
    @Bindable var workspace: CoreWorkspaceSession
    @State private var editor: CoreDocumentEditorSession
    init(workspace: CoreWorkspaceSession, proposal: ClipboardRichProposal) {
        self.workspace = workspace; _editor = State(initialValue: CoreDocumentEditorSession(proposal.record.document))
    }
    var body: some View {
        CoreDocumentEditor(editor: editor, actions: workspace.documentActions(editor, save: {}, discard: {}),
            readOnly: true, allowsLocationOpen: false)
    }
}

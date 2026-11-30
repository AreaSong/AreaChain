import ApplicationCore
import Domain
import SwiftUI

/// 持久binding始终可见；重开后未核对状态不会冒充目标已写入。
struct CoreOCROutputPanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var ocr: CoreOCRSession
    @Bindable var outputs: CoreOCROutputs
    let job: OCRJobSnapshot
    let previewID: UUID
    let selectionSource: CoreOCRSelectionSource?
    var readOnly = false
    @State private var titleFocused = false
    @State private var targetFocused = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookDivider()
            DaybookSectionHeader(title: "ocr.output.title", icon: "square.and.arrow.up")
            ForEach(job.bindings.map { CoreOCROutputProjection(binding: $0) }) { value in
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    HStack {
                        Text(LocalizedStringKey(value.operationKey))
                        Text(value.title ?? L10n.string("content.untitled", locale: locale))
                    }.font(DaybookType.body)
                    Text(L10n.format("ocr.output.sourceRevision", locale: locale, value.revisionLabel))
                    Text(L10n.format("ocr.output.request", locale: locale, value.requestLabel))
                        .textSelection(.enabled)
                    Text(LocalizedStringKey(outputs.message(for: value.id)))
                    HStack {
                        Button("ocr.action.output-resolve") {
                            workspace.invokeOCROutput(.resolve, input: .init(job: job.definition.reference,
                                request: value.id, expectedJob: job.definition.reference, previewID: previewID, selectionSource: selectionSource))
                        }
                        if !readOnly {
                            Button("ocr.action.output-retry") {
                                workspace.invokeOCROutput(.retry, input: .init(job: job.definition.reference,
                                    request: value.id, expectedJob: job.definition.reference, previewID: previewID, selectionSource: selectionSource))
                            }
                        }
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(ocr.isBusy)
                }.font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ocr.output.binding")
            }
            if job.isComplete && !readOnly { outputControls }
        }.accessibilityElement(children: .contain)
        .accessibilityIdentifier("ocr.output.panel")
    }
    private var outputControls: some View {
        let draft = outputs.draft(job: job.definition.reference)
        let enabled = !ocr.isBusy && ocr.pending[job.definition.reference] == nil && outputs.settled(job.bindings)
        return VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text("ocr.output.explicitOnly").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            DaybookInputShell(kind: .editor, focused: titleFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: .init(get: { draft.title }, set: { draft.title = $0 }),
                    placeholder: L10n.string("ocr.output.newTitle", locale: locale), focus: $titleFocused,
                    onSubmit: {}, allowsShiftNewline: false).accessibilityIdentifier("ocr.output.newTitle")
            }, trailing: { EmptyView() })
            HStack {
                Button("ocr.action.new-record") { submit(.newRecord, draft: draft) }
                Button("ocr.action.new-task") { submit(.newTask, draft: draft) }
                    .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(!enabled)
            DaybookInputShell(kind: .editor, focused: targetFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: .init(get: { draft.targetName }, set: { draft.targetName = $0 }),
                    placeholder: L10n.string("ocr.output.targetName", locale: locale), focus: $targetFocused,
                    onSubmit: {}, allowsShiftNewline: false).accessibilityIdentifier("ocr.output.targetName")
            }, trailing: { EmptyView() })
            HStack {
                Button("ocr.action.append-record") { submit(.appendRecord, draft: draft) }
                Button("ocr.action.append-task") { submit(.appendTask, draft: draft) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .disabled(!enabled || draft.targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
    private func submit(_ operation: CoreOCROutputOperation, draft: CoreOCROutputDraft) {
        workspace.invokeOCROutput(operation, input: .init(job: job.definition.reference, title: draft.title.isEmpty ? nil : draft.title,
            targetName: draft.targetName, expectedJob: job.definition.reference, previewID: previewID, selectionSource: selectionSource))
    }
}

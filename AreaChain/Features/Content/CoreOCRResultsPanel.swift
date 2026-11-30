import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

/// 结果留在原资源预览；编辑值与引擎原观察分开，未保存文字不会成为命令。
struct CoreOCRResultsPanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var ocr: CoreOCRSession
    let previewID: UUID
    var readOnly = false
    @Environment(\.locale) private var locale
    @State private var focused = false
    @State private var autocomplete = SyntaxAutocompleteState()

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookDivider()
            DaybookSectionHeader(title: "ocr.results", icon: "text.viewfinder")
            Text(LocalizedStringKey(ocr.messageKey)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ocr.feedback")
            if ocr.canCancel {
                Button("ocr.action.cancel") { workspace.invokeOCR(.cancel) }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            if let job = ocr.activeJob {
                jobContent(job)
            } else {
                let renderedListSource = ocr.listSource
                ForEach(ocr.listed, id: \.self) { reference in
                    if let job = ocr.jobs[reference] {
                        Button {
                            workspace.invokeOCR(.open, input: .init(job: reference, previewID: previewID, listSource: renderedListSource))
                        } label: {
                            HStack(spacing: DaybookSpacing.sm) {
                                Text(job.definition.createdAt.value, style: .date)
                                Text(job.definition.createdAt.value, style: .time)
                                Text(L10n.format("ocr.pageCount", locale: locale, job.pages.count))
                                Text(job.isComplete ? "ocr.complete" : "ocr.stopped")
                            }
                        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(ocr.isBusy)
                    }
                }
                if ocr.next != nil, let source = ocr.listSource {
                    Button("ocr.action.more") {
                        workspace.invokeOCR(.more, input: .init(sources: [source.source], listSource: source))
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
            }
            pending
        }
        .padding(DaybookSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .daybookSurface(.card)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ocr.results.panel")
    }

    @ViewBuilder private func jobContent(_ job: OCRJobSnapshot) -> some View {
        let reference = job.definition.reference
        let selection = ocr.selectionSource
        Text(L10n.format("ocr.progress", locale: locale, job.pages.filter { $0.result?.isSuccess == true }.count, job.pages.count))
            .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
        if !readOnly && !job.isComplete && !ocr.isBusy {
            Button("ocr.action.resume") { workspace.invokeOCR(.resume, input: .init(job: reference, previewID: previewID,
                        expectedJob: reference, selectionSource: selection)) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(ocr.pending[reference] != nil)
        }
        ForEach(Array(job.pages.enumerated()), id: \.offset) { ordinal, page in
            Button {
                workspace.invokeOCR(.page, input: .init(job: reference, ordinal: ordinal, previewID: previewID,
                    expectedJob: reference, selectionSource: selection))
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
                    Text(workspace.referenceDisplayTitle(page.input.source.object) ?? L10n.string("content.untitled", locale: locale))
                    Text(L10n.format("ocr.sourcePage", locale: locale, page.input.page))
                    Text(LocalizedStringKey(status(page)))
                    if ordinal == ocr.selectedOrdinal { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
        if let outputs = ocr.outputs {
            CoreOCROutputPanel(workspace: workspace, ocr: ocr, outputs: outputs, job: job,
                previewID: previewID, selectionSource: selection, readOnly: readOnly)
        }
        if job.pages.indices.contains(ocr.selectedOrdinal) {
            let ordinal = ocr.selectedOrdinal, page = job.pages[ordinal]
            if let result = page.result, result.isSuccess, let draft = try? ocr.draft(job: reference, ordinal: ordinal) {
                if readOnly {
                    Text(verbatim: draft.text).textSelection(.enabled)
                    Button("ocr.action.discard") {
                        workspace.invokeOCR(.discard, input: .init(job: reference, ordinal: ordinal,
                            previewID: previewID, expectedJob: reference, expectedOrdinal: ordinal, selectionSource: selection))
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(!draft.isDirty || ocr.isBusy)
                } else { resultEditor(draft, job: reference, ordinal: ordinal, selection: selection) }
                Text("ocr.original").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                Text(result.text).font(DaybookType.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let raster = result.rasterSize {
                    Text(L10n.format("ocr.pixelSize", locale: locale, raster.width, raster.height))
                        .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
            }
        }
    }

    private func resultEditor(_ draft: CoreOCRTextDraft, job: OCRJobRef, ordinal: Int, selection: CoreOCRSelectionSource?) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(draft.isDirty ? "ocr.unsavedCorrection" : "ocr.editableResult").font(DaybookType.caption)
            DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
                DaybookTextEditor(text: .init(get: { draft.text }, set: { draft.text = $0 }), focused: $focused,
                    placeholder: L10n.string("ocr.editableResult", locale: locale), autocomplete: autocomplete, availableTags: [],
                    highlightsSyntax: false, onSubmit: { save(job, ordinal: ordinal, selection: selection) })
                    .accessibilityIdentifier("ocr.result.editor")
            }, trailing: { EmptyView() })
            HStack(spacing: DaybookSpacing.sm) {
                Button("ocr.action.revise") { save(job, ordinal: ordinal, selection: selection) }.disabled(ocr.isBusy || ocr.pending[job] != nil)
                Button("ocr.action.discard") {
                    workspace.invokeOCR(.discard, input: .init(job: job, ordinal: ordinal, previewID: previewID, expectedJob: job,
                        expectedOrdinal: ordinal, selectionSource: selection))
                }.disabled(ocr.isBusy || ocr.pending[job] != nil)
                if ocr.canCopy {
                    Button("ocr.action.copy") {
                        workspace.invokeOCR(.copy, input: .init(job: job, ordinal: ordinal, previewID: previewID, expectedJob: job,
                            expectedOrdinal: ordinal, selectionSource: selection))
                    }
                    .accessibilityIdentifier("ocr.copy")
                }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }.id(draft.id)
    }
    private func save(_ job: OCRJobRef, ordinal: Int, selection: CoreOCRSelectionSource?) {
        workspace.invokeOCR(.revise, input: .init(job: job, ordinal: ordinal, previewID: previewID, expectedJob: job,
                        expectedOrdinal: ordinal, selectionSource: selection))
    }
    @ViewBuilder private var pending: some View {
        if let source = ocr.visibleSource {
            ForEach(ocr.visiblePending(source: source)) { value in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(L10n.format("ocr.pending.operation", locale: locale, value.operationLabel))
                    HStack {
                        Text(workspace.referenceDisplayTitle(value.source.object) ?? L10n.string("content.untitled", locale: locale))
                        Text(L10n.format("ocr.sourcePage", locale: locale, value.page))
                        Text(LocalizedStringKey(value.operationKey))
                    }.font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    Text("ocr.uncertain").font(DaybookType.caption)
                    HStack {
                        Button("ocr.action.resolve") { workspace.invokeOCR(.resolve, input: .init(job: value.job, previewID: previewID)) }
                        if !readOnly {
                            Button("ocr.action.retry") { workspace.invokeOCR(.retry, input: .init(job: value.job, previewID: previewID)) }
                        }
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(ocr.isBusy)
                }
            }
        }
    }

    private func status(_ page: OCRPageSnapshot) -> String {
        guard let result = page.result else { return "ocr.waiting" }
        switch result.state {
        case .recognized: return page.editedText == nil ? "ocr.recognized" : "ocr.revised"
        case .noText: return "ocr.noText"
        case .failed(let reason): return "ocr.failure." + reason.rawValue
        }
    }
}

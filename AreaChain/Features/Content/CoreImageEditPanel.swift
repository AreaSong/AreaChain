import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

/// 唯一资源预览内的编辑面板；参数仍走注册动作，原图与派生预览不冒作已保存版本。
struct CoreImageEditPanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var images: CoreImageEditSession
    let source: ContentVersionRef
    let previewID: UUID
    var readOnly = false
    @State private var textFocused = false
    @State private var textAutocomplete = SyntaxAutocompleteState()
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookSectionHeader(title: "image.edit.title", icon: "crop")
            if !readOnly { HStack {
                Button("image.action.open") { invoke(.open) }
                Button("image.action.origin") { invoke(.origin) }
                Button("image.action.list") { invoke(.list) }
                Button("image.action.drafts") { invoke(.drafts) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy) }
            Text(LocalizedStringKey(images.messageKey)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            Text(LocalizedStringKey(images.draftPersistenceMessage)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            if let draft = images.activeDraft, draft.source == source {
                if readOnly { retainedDraft(draft) } else { editor(draft) }
            }
            if let origin = images.originSnapshot { originInfo(origin) }
            ForEach(images.storedDrafts, id: \.reference) { item in
                VStack(alignment: .leading) {
                    Text(item.body.baseline.metadata.name)
                    Text(item.reference.draft.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    Button("image.action.restore-draft") { invoke(.restoreDraft, extra: .init(storedDraft: item.reference)) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
                }
            }
            if images.nextDraft != nil {
                let generation = images.draftListGeneration
                Button("image.action.more-drafts") { invoke(.moreDrafts, extra: .init(listGeneration: generation)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
            }
            ForEach(images.pendingOutputs, id: \.reference) { item in
                recovery(reference: item.reference, source: item.source, name: item.name, status: "image.edit.uncertain")
            }
            ForEach(images.savedItems.filter { !images.pendingReferences.contains($0.reference) }, id: \.reference) { item in saved(item) }
            if images.nextSaved != nil {
                let generation = images.savedListGeneration
                Button("image.action.more") { invoke(.more, extra: .init(listGeneration: generation)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
            }
        }.padding(DaybookSpacing.sm).frame(maxWidth: .infinity, alignment: .leading).daybookSurface(.card)
            .accessibilityElement(children: .contain).accessibilityIdentifier("image.edit.panel")
    }
    private func retainedDraft(_ draft: CoreImageEditDraft) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(draft.baseline.metadata.name).font(DaybookType.body)
            ForEach(ImageEditDraftField.allCases, id: \.rawValue) { field in
                if !draft.field(field).isEmpty {
                    Text(LocalizedStringKey(retainedLabel(field))).font(DaybookType.caption)
                    Text(verbatim: draft.field(field)).textSelection(.enabled)
                }
            }
            ForEach(draft.operations.indices, id: \.self) { index in
                let (label, values) = retainedOperation(draft.operations[index])
                Text(LocalizedStringKey(label)).font(DaybookType.caption)
                Text(verbatim: values).textSelection(.enabled)
            }
            if let command = draft.command { Text(verbatim: command.text).textSelection(.enabled) }
            Button("image.action.discard") { invoke(.discard, draft: draft) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
        }
    }

    private func retainedLabel(_ field: ImageEditDraftField) -> String {
        "image.edit." + (field == .size ? "fontSize" : field.rawValue)
    }

    private func retainedOperation(_ operation: ImageEditOperation) -> (String, String) {
        func rect(_ value: ImagePixelRect) -> String { "\(value.x), \(value.y), \(value.width), \(value.height)" }
        func color(_ value: ImageRGBA8) -> String { "\(value.red), \(value.green), \(value.blue), \(value.alpha)" }
        switch operation {
        case .crop(let value): return ("image.action.crop", rect(value))
        case .rotateClockwise90: return ("image.action.rotate", "90°")
        case .redact(let value): return ("image.action.redact", rect(value.rect) + " · \(value.red), \(value.green), \(value.blue)")
        case .text(let value):
            return ("image.action.text", [value.text, rect(value.rect), value.fontPostScriptName, String(value.fontSize), color(value.color)]
                .joined(separator: "\n"))
        case .arrow(let value):
            let coordinates = "\(value.start.x), \(value.start.y) → \(value.end.x), \(value.end.y)"
            let widths = "\(value.strokeWidth), \(value.headLength), \(value.headWidth)"
            return ("image.action.arrow", [coordinates, widths, color(value.color)].joined(separator: "\n"))
        }
    }
    private func editor(_ draft: CoreImageEditDraft) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text("image.edit.fixedInput").font(DaybookType.caption)
            Text(draft.source.contentRevision.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            HStack {
                Button("image.action.rotate") { invoke(.rotate, draft: draft) }
                Button("image.action.undo") { invoke(.undo, draft: draft) }.disabled(!draft.canUndo)
                Button("image.action.redo") { invoke(.redo, draft: draft) }.disabled(!draft.canRedo)
                Button("image.action.preview") { invoke(.preview, draft: draft) }.disabled(images.isBusy)
                    .accessibilityIdentifier("image.edit.preview.button")
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            CoreImageEditParameter(key: "image.edit.rect", text: binding(draft, .rect))
            CoreImageEditParameter(key: "image.edit.color", text: binding(draft, .color))
            HStack {
                Button("image.action.crop") { edit(.crop, draft: draft) }
                Button("image.action.redact") { edit(.redact, draft: draft) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            DaybookInputShell(kind: .editor, focused: textFocused, leading: { EmptyView() }, field: {
                DaybookTextEditor(text: binding(draft, .text), focused: $textFocused, placeholder: "", autocomplete: textAutocomplete,
                    availableTags: [], highlightsSyntax: false, onSubmit: {})
                    .frame(minHeight: DaybookMetrics.inputHeight * 3)
                    .accessibilityLabel(Text("image.edit.text")).accessibilityIdentifier("image.edit.text")
            }, trailing: { EmptyView() })
            CoreImageEditParameter(key: "image.edit.font", text: binding(draft, .font))
            CoreImageEditParameter(key: "image.edit.fontSize", text: binding(draft, .size))
            Button("image.action.text") { edit(.text, draft: draft) }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            CoreImageEditParameter(key: "image.edit.points", text: binding(draft, .points))
            CoreImageEditParameter(key: "image.edit.stroke", text: binding(draft, .stroke))
            CoreImageEditParameter(key: "image.edit.head", text: binding(draft, .head))
            Button("image.action.arrow") { edit(.arrow, draft: draft) }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            if let output = draft.preview {
                Text("image.edit.preview.unsaved").font(DaybookType.caption)
                Image(decorative: output.image, scale: 1).resizable().scaledToFit().accessibilityLabel(Text("image.edit.preview"))
            }
            HStack {
                Button("image.action.save-draft") { invoke(.saveDraft, draft: draft) }
                Button("image.action.restore-command") { invoke(.restoreCommand, draft: draft) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
            CoreImageEditParameter(key: "image.edit.format", text: binding(draft, .format))
            if draft.field(.format) == "jpeg" {
                CoreImageEditParameter(key: "image.edit.jpegQuality", text: binding(draft, .jpegQuality))
                CoreImageEditParameter(key: "image.edit.jpegBackground", text: binding(draft, .jpegBackground))
            }
            CoreImageEditParameter(key: "image.edit.copyName", text: binding(draft, .copyName))
            HStack {
                Button("image.action.save-new-version") { save(.saveNewVersion, draft: draft) }
                    .accessibilityIdentifier("image.edit.save.button")
                Button("image.action.save-copy") { save(.saveCopy, draft: draft) }
                Button("image.action.discard") { invoke(.discard, draft: draft) }
                Button("image.action.close") { invoke(.close, draft: draft) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
            if workspace.resourceDelivery != nil {
                HStack {
                    Button("image.delivery.action.copyResult") { deliver(.copyResult, draft: draft) }
                        .accessibilityIdentifier("image.delivery.copyResult")
                    Button("image.delivery.action.exportResult") { deliver(.exportResult, draft: draft) }
                        .accessibilityIdentifier("image.delivery.exportResult")
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(workspace.resourceDelivery?.isBusy == true)
            }
        }
    }
    private func binding(_ draft: CoreImageEditDraft, _ key: ImageEditDraftField) -> Binding<String> {
        .init(get: { draft.field(key) }, set: { draft.setField(key, $0) })
    }
    private func invoke(_ operation: CoreImageEditOperation, draft: CoreImageEditDraft? = nil, extra: CoreImageEditActionInput = .init()) {
        var input = extra; input.source = source; input.previewID = previewID; input.draftID = draft?.id
        workspace.invokeImageEdit(operation, input: input)
    }
    private func edit(_ operation: CoreImageEditOperation, draft: CoreImageEditDraft) {
        do {
            let fields = Dictionary(uniqueKeysWithValues: ImageEditDraftField.allCases.map { ($0.rawValue, draft.field($0)) })
            let operationValue = try CoreImageEditCommandParameters.operation(operation, fields: fields)
            invoke(operation, draft: draft, extra: .init(operation: operationValue))
        } catch { workspace.tasks.reportFeedback("image.edit.invalid") }
    }
    private func save(_ operation: CoreImageEditOperation, draft: CoreImageEditDraft) {
        do { invoke(operation, draft: draft, extra: .init(format: try encoding(draft), name: draft.field(.copyName))) }
        catch { workspace.tasks.reportFeedback("image.edit.format.required") }
    }
    private func encoding(_ draft: CoreImageEditDraft) throws -> ImageOutputEncoding {
        try CoreImageOutputParameters.draftEncoding(draft)
    }
    private func deliver(_ operation: CoreResourceDeliveryOperation, draft: CoreImageEditDraft) {
        do {
            let format = try encoding(draft), name = draft.field(.copyName)
            workspace.invokeResourceDelivery(operation, input: .init(source: source, previewID: previewID, draftID: draft.id,
                encoding: format, name: name.isEmpty ? "edited." + format.fileExtension : name))
        } catch { workspace.tasks.reportFeedback("image.edit.format.required") }
    }
    private func originInfo(_ item: ImageEditSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text("image.edit.origin.ready").font(DaybookType.caption)
            Text(item.input.definition.source.contentRevision.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
        }
    }
    private func saved(_ item: ImageEditSnapshot) -> some View {
        recovery(reference: item.reference, source: item.input.definition.source, name: item.input.target.metadata.name,
            status: outputStatus(item.publication))
    }
    private func outputStatus(_ publication: CommitOutcome<ResourceSnapshot>?) -> String {
        switch publication {
        case .committed, .alreadyCommitted: "image.edit.saved"
        case .rejected: "image.edit.rejected"
        case .indeterminate: "image.edit.uncertain"
        default: "image.edit.preparedRecord"
        }
    }
    private func recovery(reference: CommitRequestRef, source: ContentVersionRef, name: String, status: String) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text(name).font(DaybookType.body)
            Text(source.contentRevision.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text(reference.invocation.rawValue.uuidString + " / " + reference.request.rawValue.uuidString)
                .font(DaybookType.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(status)).font(DaybookType.caption)
            HStack {
                Button("image.action.resolve") { invoke(.resolve, extra: .init(request: reference)) }
                Button("image.action.adopt-output") { invoke(.adoptOutput, draft: images.activeDraft, extra: .init(request: reference)) }
                    .disabled(readOnly || images.activeDraft == nil)
                Button("image.action.retry") { invoke(.retry, extra: .init(request: reference)) }
                    .accessibilityIdentifier("image.edit.retry." + reference.request.rawValue.uuidString)
                    .disabled(readOnly)
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(images.isBusy)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("image.edit.output." + reference.request.rawValue.uuidString)
    }

}

private struct CoreImageEditParameter: View {
    let key: String
    @Binding var text: String
    @Environment(\.locale) private var locale
    @State private var focused = false
    var body: some View {
        DaybookInputShell(kind: .composer, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextField(text: $text, placeholder: L10n.string(String.LocalizationValue(key), locale: locale), focus: $focused,
                availableTags: [], onSubmit: {}, allowsShiftNewline: false)
                .accessibilityLabel(Text(LocalizedStringKey(key))).accessibilityIdentifier(key)
        }, trailing: { EmptyView() })
    }
}

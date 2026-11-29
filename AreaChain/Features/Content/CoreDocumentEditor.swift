import CoreContracts
import Domain
import SwiftUI

struct CoreDocumentEditorActions {
    var apply: (CoreDocumentOperation) -> Void
    var save: () -> Void
    var discard: () -> Void
    var insertReference: () -> Void
    var changeReference: (BodyBlockID) -> Void
    var openReference: (RelationRef) -> Void
    var locate: (BodyLocation.Position) -> Void
    var referenceTitle: (RelationRef) -> String
    var importCSV: (() -> Void)?
    var exportCSV: ((ContentDocument, ContentBlock) -> Void)?
    var tableDelivery: CoreDocumentTableDeliveryControls?
    var readOnlyBlock: ((ContentBlock) -> AnyView?)?
}

/// 同一结构化编辑组件用于事项说明与记录正文；View仅产生typed意图，修改交共同应用入口。
struct CoreDocumentEditor: View {
    @Bindable var editor: CoreDocumentEditorSession
    let actions: CoreDocumentEditorActions
    var readOnly = false
    var allowsLocationOpen = true
    var showsBlockControls = true
    @Environment(\.locale) private var locale

    var body: some View {
        let tableNumbers = Dictionary(uniqueKeysWithValues: CoreDocumentOperations.tableBlocks(in: editor.document)
            .enumerated().map { ($0.element.id, $0.offset + 1) })
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            if !readOnly { toolbar }
            ForEach(Array(editor.document.blocks.enumerated()), id: \.element.id) { index, block in
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    if readOnly, let custom = actions.readOnlyBlock?(block) { custom }
                    else {
                        if showsBlockControls { blockToolbar(block, index: index, tableNumber: tableNumbers[block.id]) }
                        content(block)
                    }
                }
                .id(BodyLocation.Position.block(block.id))
                .background {
                    if readOnly, editor.location == .block(block.id) {
                        CoreDocumentLocationReveal(requestID: editor.id, topOnly: true)
                    }
                }
            }
            if let delivery = actions.tableDelivery { delivery }
            if !readOnly { HStack {
                Button("core.tasks.save", action: actions.save)
                Button("content.draft.discard", action: actions.discard)
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)) }
        }
        .background {
            if readOnly, editor.location == .object {
                CoreDocumentLocationReveal(requestID: editor.id, topOnly: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content.structured.editor")
    }

    private var toolbar: some View {
        HStack(spacing: DaybookSpacing.sm) {
            Menu {
                ForEach(CoreDocumentTextKind.allCases, id: \.rawValue) { kind in
                    Button(LocalizedStringKey("content.kind." + kind.rawValue)) {
                        actions.apply(.insertText(kind, text: "", before: nil))
                    }
                }
                Button("content.table.add") { actions.apply(.insertTable(before: nil)) }
                Button("content.reference.add", action: actions.insertReference)
            } label: { Label("content.block.add", systemImage: "plus") }
            .menuStyle(.borderlessButton)
            if let importCSV = actions.importCSV {
                Button("content.table.csv.import", action: importCSV).accessibilityIdentifier("content.table.csv.import")
            }
            Button("content.draft.undo") { actions.apply(.undoDraft) }.disabled(!editor.canUndo)
            Button("content.draft.redo") { actions.apply(.redoDraft) }.disabled(!editor.canRedo)
            Spacer(minLength: DaybookSpacing.sm)
        }
        .font(DaybookType.caption)
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
    }

    private func blockToolbar(_ block: ContentBlock, index: Int, tableNumber: Int?) -> some View {
        let baseline = editor.baseline
        return HStack(spacing: DaybookSpacing.xs) {
            Text(kindTitle(block, tableNumber: tableNumber)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            Spacer()
            if tableNumber != nil, let exportCSV = actions.exportCSV {
                DaybookIconButton(systemName: "square.and.arrow.up", label: "content.table.csv.exportSaved", size: .inline) {
                    exportCSV(baseline, block)
                }.accessibilityIdentifier("content.table.csv.exportSaved")
            }
            DaybookIconButton(systemName: "arrow.up", label: "content.move.up", size: .inline) {
                move(block.id, offset: -1)
            }.disabled(readOnly || index == 0)
            DaybookIconButton(systemName: "arrow.down", label: "content.move.down", size: .inline) {
                move(block.id, offset: 1)
            }.disabled(readOnly || index + 1 == editor.document.blocks.count)
            DaybookIconButton(systemName: "scope", label: "content.location.open", size: .inline) {
                actions.locate(.block(block.id))
            }.disabled(!allowsLocationOpen)
            DaybookIconButton(systemName: "minus.circle", label: "content.block.remove", size: .inline) {
                actions.apply(.removeBlock(block.id))
            }.disabled(readOnly)
        }
    }

    @ViewBuilder private func content(_ block: ContentBlock) -> some View {
        switch block.content {
        case .table(let table):
            CoreDocumentTableEditor(editor: editor, block: block.id, table: table, actions: actions, readOnly: readOnly, allowsLocationOpen: allowsLocationOpen)
        case .reference(_, let relation):
            HStack {
                Button { actions.openReference(relation) } label: {
                    Label(actions.referenceTitle(relation), systemImage: "link")
                }
                .accessibilityIdentifier("content.reference.open." + block.id.rawValue.uuidString)
                Spacer()
                if !readOnly { Button("content.reference.change") { actions.changeReference(block.id) } }
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        case .listItem(.checklist(let checked), _):
            HStack(alignment: .top) {
                Button { actions.apply(.checklist(block.id, !checked)) } label: {
                    Image(systemName: checked ? "checkmark.square" : "square")
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityLabel(Text("content.checklist.toggle")).disabled(readOnly)
                text(block)
            }
        case .listItem(.numbered(let number), _):
            HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                listMarker("\(number).", block: block.id)
                text(block)
            }
        case .listItem(.bullet, _):
            HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                listMarker("•", block: block.id)
                text(block)
            }
        default: text(block)
        }
    }

    private func listMarker(_ value: String, block: BodyBlockID) -> some View {
        Text(verbatim: value).font(DaybookType.body).foregroundStyle(DaybookPalette.text.secondary)
            .accessibilityIdentifier("content.list.marker." + block.rawValue.uuidString)
    }

    @ViewBuilder private func text(_ block: ContentBlock) -> some View {
        if readOnly {
            Text(literalText(block)).textSelection(.enabled).font(DaybookType.body)
        } else { CoreDocumentTextInput(text: Binding(get: { (try? editor.text(at: .block(block.id))) ?? literalText(block) },
            set: { actions.apply(.setText(block.id, $0)) }), placeholder: L10n.string("core.tasks.body", locale: locale),
            submit: actions.save)
        .frame(height: DaybookMetrics.inputHeight * 2) }
    }

    private func move(_ id: BodyBlockID, offset: Int) {
        let blocks = editor.document.blocks
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        if offset < 0, index > 0 { actions.apply(.moveBlock(id, before: blocks[index - 1].id)) }
        if offset > 0, index + 1 < blocks.count {
            actions.apply(.moveBlock(id, before: index + 2 < blocks.count ? blocks[index + 2].id : nil))
        }
    }

    private func literalText(_ block: ContentBlock) -> String {
        switch block.content {
        case .paragraph(let text), .quote(let text), .heading(_, let text), .listItem(_, let text), .code(_, let text): text
        case .table, .reference: ""
        }
    }

    private func kindTitle(_ block: ContentBlock, tableNumber: Int?) -> String {
        if let tableNumber { return L10n.format("content.table.number", locale: locale, tableNumber) }
        let key: String
        switch block.content {
        case .paragraph: key = "paragraph"
        case .heading: key = "heading"
        case .quote: key = "quote"
        case .code: key = "code"
        case .table: key = "table"
        case .reference: key = "reference"
        case .listItem(let marker, _):
            switch marker {
            case .bullet: key = "bullet"
            case .numbered: key = "numbered"
            case .checklist: key = "checklist"
            }
        }
        return L10n.string(String.LocalizationValue("content.kind." + key), locale: locale)
    }
}

struct CoreDocumentTextInput: View {
    @Binding var text: String
    let placeholder: String
    var submit: () -> Void
    var onMarkedTextChange: ((Bool) -> Void)?
    @State private var focused = false
    @State private var autocomplete = SyntaxAutocompleteState()

    var body: some View {
        DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextEditor(text: $text, focused: $focused, placeholder: placeholder,
                autocomplete: autocomplete, availableTags: [], highlightsSyntax: false, onSubmit: submit, onMarkedTextChange: onMarkedTextChange)
        }, trailing: { EmptyView() })
    }
}

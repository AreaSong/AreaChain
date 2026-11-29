import ApplicationCore
import CoreContracts
import SwiftUI

/// 与原剪贴板共用页面；有序批次不是长期集合。
struct CoreClipboardFilesPanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var files: CoreClipboardFilesSession
    let busy: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookDivider()
            DaybookSectionHeader(title: "clipboard.files.title", icon: "doc.on.doc", count: files.observations.count)
            if files.hasSource {
                HStack {
                    button(.sample).disabled(busy); button(.observe).disabled(busy)
                    button(.cancel).disabled(!files.canCancelObservation)
                }
                Text("clipboard.files.scope").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(LocalizedStringKey(files.messageKey)).font(DaybookType.caption).accessibilityIdentifier("clipboard.files.feedback")
            ForEach(files.observations, id: \.input.observation) { value in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(value.input.observation.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    ForEach(Array(value.input.members.enumerated()), id: \.element.id) { index, member in
                        Text("\(index + 1). \(member.resource.content.filename)").font(DaybookType.body)
                    }
                    button(.retain, input: .init(observation: value.input.observation))
                    if workspace.collections != nil {
                        CoreClipboardCollectControls(workspace: workspace, files: files, observation: value.input.observation)
                    }
                }.disabled(busy)
            }
            HStack { Text("clipboard.files.batches").font(DaybookType.title); Spacer(); button(.list) }.disabled(busy)
            ForEach(files.rows, id: \.input.reference) { row in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(row.input.reference.batch.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    HStack { button(.resolve, input: .init(batch: row.input.reference)); button(.retry, input: .init(batch: row.input.reference)) }
                    if let collection = row.collection {
                        Text(collection.current.title).font(DaybookType.body)
                        if collection.current.isDeleted {
                            Text("clipboard.files.collectionDeleted").font(DaybookType.caption)
                        } else {
                            button(.openCollection, input: .init(batch: row.input.reference))
                        }
                    } else if row.input.collectionRequest != nil {
                        Text("clipboard.files.collectionPending").font(DaybookType.caption)
                    }
                    ForEach(Array(row.items.enumerated()), id: \.element.member.id) { index, item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(index + 1). \(item.member.resource.content.filename)").font(DaybookType.body)
                                Text(item.outcome == nil ? "clipboard.files.unfinished" : "clipboard.files.completed").font(DaybookType.caption)
                                Text(item.member.id.uuidString).font(DaybookType.caption).textSelection(.enabled)
                            }
                            Spacer()
                            button(.open, input: .init(batch: row.input.reference, member: item.member.id))
                                .disabled(!files.verified.contains(item.member.request.reference))
                        }
                    }
                }.disabled(busy).accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.files.batch")
            }
            ForEach(files.pending.keys.filter { ref in !files.rows.contains { $0.input.reference == ref } }
                .sorted { $0.batch.uuidString < $1.batch.uuidString }, id: \.self) { ref in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text("clipboard.files.uncertain").font(DaybookType.caption)
                    Text(ref.batch.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    HStack { button(.resolve, input: .init(batch: ref)); button(.retry, input: .init(batch: ref)) }
                }.disabled(busy)
            }
            if files.next != nil { button(.more).disabled(busy) }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.files.panel")
    }
    private func button(_ operation: CoreClipboardFilesOperation, input: CoreClipboardFilesActionInput = .init()) -> some View {
        Button(LocalizedStringKey("clipboard.files.action." + operation.rawValue)) { workspace.invokeFiles(operation, input: input) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("clipboard." + operation.rawValue)
    }
}

private struct CoreClipboardCollectControls: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var files: CoreClipboardFilesSession
    let observation: UUID
    @Environment(\.locale) private var locale
    @State private var focused = false

    var body: some View {
        DaybookInputShell(kind: .composer, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextField(text: Binding(get: { draft.title }, set: { files.editCollectionDraft(observation, title: $0) }),
                placeholder: L10n.string("clipboard.files.collectionTitle", locale: locale),
                focus: $focused, onSubmit: collect, allowsShiftNewline: false)
                .accessibilityIdentifier("clipboard.files.collectionTitle")
        }, trailing: { EmptyView() })
        DaybookSegmentedControl(selection: Binding(get: { draft.mode }, set: { files.editCollectionDraft(observation, mode: $0) }), options: [
            DaybookSegmentOption(.current, "clipboard.files.collectionMode.current"),
            DaybookSegmentOption(.fixed, "clipboard.files.collectionMode.fixed")
        ])
        Button("clipboard.files.action.import-and-collect", action: collect)
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("clipboard.import-and-collect")
    }

    private var draft: CoreFileImportCollectionInput { files.collectionDraft(observation) }

    private func collect() {
        workspace.invokeFiles(.collect, input: .init(observation: observation, collectionTitle: draft.title, collectionMode: draft.mode))
    }
}

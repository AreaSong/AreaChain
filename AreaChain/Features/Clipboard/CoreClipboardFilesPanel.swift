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
            HStack {
                button(.sample).disabled(busy); button(.observe).disabled(busy)
                button(.cancel).disabled(!files.canCancelObservation)
            }
            Text("clipboard.files.scope").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(files.messageKey)).font(DaybookType.caption).accessibilityIdentifier("clipboard.files.feedback")
            ForEach(files.observations, id: \.input.observation) { value in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(value.input.observation.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    ForEach(Array(value.input.members.enumerated()), id: \.element.id) { index, member in
                        Text("\(index + 1). \(member.resource.content.filename)").font(DaybookType.body)
                    }
                    button(.retain, input: .init(observation: value.input.observation))
                }.disabled(busy)
            }
            HStack { Text("clipboard.files.batches").font(DaybookType.title); Spacer(); button(.list) }.disabled(busy)
            ForEach(files.rows, id: \.input.reference) { row in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(row.input.reference.batch.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    HStack { button(.resolve, input: .init(batch: row.input.reference)); button(.retry, input: .init(batch: row.input.reference)) }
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

import ApplicationCore
import CoreContracts
import SwiftUI

/// 原剪贴板路由的隔离核心内容；资源预览与固定正文引用沿原工作台。
struct CoreClipboardContent: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var clipboard: CoreClipboardSession
    @Environment(\.locale) private var locale
    @State private var focused = false
    private var busy: Bool { clipboard.work != nil }
    var body: some View {
        DaybookPage(title: "window.clipboard", systemImage: "clipboard", minWidth: 480, minHeight: 480) {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    HStack {
                        button(.sample); button(.observe); button(.clear)
                    }.disabled(busy)
                    DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
                        DaybookTextField(text: $clipboard.name, placeholder: L10n.string("resources.name", locale: locale),
                            focus: $focused, onSubmit: {}, allowsShiftNewline: false)
                            .accessibilityLabel(Text("resources.name")).accessibilityIdentifier("clipboard.retention.name")
                    }, trailing: { EmptyView() })
                    Text(LocalizedStringKey(clipboard.messageKey)).font(DaybookType.caption)
                        .foregroundStyle(DaybookPalette.text.secondary).accessibilityIdentifier("clipboard.retention.feedback")
                    DaybookSectionHeader(title: "clipboard.retention.history", icon: "clipboard", count: clipboard.observations.count)
                    ForEach(clipboard.observations) { item in
                        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                            Text(item.filename).font(DaybookType.body)
                            Text(item.id.uuidString).font(DaybookType.caption).textSelection(.enabled)
                            button(.retain, input: .init(observation: item.id, name: clipboard.name))
                        }.disabled(busy)
                    }
                    DaybookDivider()
                    HStack { Text("clipboard.retention.formal").font(DaybookType.title); Spacer(); button(.list) }.disabled(busy)
                    ForEach(clipboard.retentions, id: \.input.reference) { row in retention(row) }
                    ForEach(clipboard.pending.keys.filter { ref in !clipboard.retentions.contains { $0.input.reference == ref } }
                        .sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString }, id: \.self) { ref in
                        VStack(alignment: .leading) {
                            Text("clipboard.retention.uncertain").font(DaybookType.caption)
                            HStack { button(.resolve, input: .init(request: ref)); button(.retry, input: .init(request: ref)) }
                        }.disabled(busy)
                    }
                    if clipboard.next != nil { button(.more).disabled(busy) }
                }.padding(DaybookSpacing.md)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.retention.panel")
    }
    private func retention(_ row: ClipboardRetentionSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(row.input.metadata.name).font(DaybookType.body).textSelection(.enabled)
            Text(row.input.reference.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text(row.input.reference.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            if !clipboard.verified.contains(row.input.reference) { Text("clipboard.retention.unverified").font(DaybookType.caption) }
            HStack {
                button(.resolve, input: .init(request: row.input.reference))
                button(.retry, input: .init(request: row.input.reference))
                button(.open, input: .init(request: row.input.reference)).disabled(!clipboard.verified.contains(row.input.reference))
            }.disabled(busy)
        }
    }
    private func button(_ operation: CoreClipboardOperation, input: CoreClipboardActionInput = .init()) -> some View {
        Button(LocalizedStringKey("clipboard.retention.action." + operation.rawValue)) { workspace.invokeClipboard(operation, input: input) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("clipboard." + operation.rawValue)
    }
}

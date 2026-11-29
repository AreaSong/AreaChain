import ApplicationCore
import CoreContracts
import SwiftUI

/// 原剪贴板路由的隔离核心内容；资源预览与固定正文引用沿原工作台。
struct CoreClipboardContent: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var clipboard: CoreClipboardSession
    @Environment(\.locale) private var locale
    @State private var focused = false
    private var busy: Bool { clipboard.isBusy }
    var body: some View {
        DaybookPage(title: "window.clipboard", systemImage: "clipboard", minWidth: 480, minHeight: 480) {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    HStack {
                        if clipboard.hasObservationSource { button(.sample); button(.observe) }
                        button(.clear)
                    }.disabled(busy)
                    if clipboard.hasObservationSource { observationControls }
                    Text(LocalizedStringKey(clipboard.messageKey)).font(DaybookType.caption)
                        .foregroundStyle(DaybookPalette.text.secondary).accessibilityIdentifier("clipboard.retention.feedback")
                    CoreCommandFeedbackText(session: workspace.tasks, alongside: clipboard.messageKey)
                    if clipboard.hasObservationSource { observations }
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
                    if let records = clipboard.records { CoreClipboardRecordMappings(workspace: workspace, records: records, busy: busy) }
                    if let rich = clipboard.rich { CoreClipboardRichPanel(workspace: workspace, rich: rich) }
                    if let files = clipboard.files { CoreClipboardFilesPanel(workspace: workspace, files: files, busy: busy) }
                }.padding(DaybookSpacing.md)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.retention.panel")
    }
    @ViewBuilder private var observationControls: some View {
        if clipboard.records != nil { HStack { button(.sampleText); button(.observeText) }.disabled(busy) }
        originalControls
        DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextField(text: $clipboard.name, placeholder: L10n.string("resources.name", locale: locale),
                focus: $focused, onSubmit: {}, allowsShiftNewline: false)
                .accessibilityLabel(Text("resources.name")).accessibilityIdentifier("clipboard.retention.name")
        }, trailing: { EmptyView() })
    }
    @ViewBuilder private var observations: some View {
        DaybookSectionHeader(title: "clipboard.retention.history", icon: "clipboard", count: clipboard.observations.count)
        ForEach(clipboard.observations) { item in
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                Text(item.filename).font(DaybookType.body)
                Text(item.id.uuidString).font(DaybookType.caption).textSelection(.enabled)
                if let text = item.text { Text(verbatim: text).font(DaybookType.body).lineLimit(6).textSelection(.enabled) }
                if CoreClipboardOriginalFormat.matches(item) {
                    Text("clipboard.original.observation").font(DaybookType.caption)
                    if clipboard.rich != nil {
                        Button("clipboard.rich.action.convert") {
                            workspace.invokeRich(.convert, input: .init(observation: item.id, name: clipboard.name))
                        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("clipboard.convert")
                    }
                    button(.retainOriginal, input: .init(observation: item.id, name: clipboard.name))
                } else { button(item.text == nil ? .retain : .retainRecord, input: .init(observation: item.id, name: clipboard.name)) }
            }.disabled(busy)
        }
    }
    private var originalControls: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                originalButton(.sampleOriginal, format: .html)
                originalButton(.sampleOriginal, format: .rtf)
            }
            HStack {
                originalButton(.observeOriginal, format: .html)
                originalButton(.observeOriginal, format: .rtf)
            }
            Text("clipboard.original.scope").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.disabled(busy).accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.original.controls")
    }
    private func originalButton(_ operation: CoreClipboardOperation, format: CoreClipboardOriginalFormat) -> some View {
        Button(LocalizedStringKey("clipboard.original." + operation.rawValue + "." + format.rawValue)) {
            workspace.invokeClipboard(operation, input: .init(format: format))
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityIdentifier("clipboard." + operation.rawValue + "." + format.rawValue)
    }
    private func retention(_ row: ClipboardRetentionSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(row.input.metadata.name).font(DaybookType.body).textSelection(.enabled)
            if ["text/html", "application/rtf"].contains(row.input.mediaType) {
                Text("clipboard.original.archived").font(DaybookType.caption)
                Text(row.input.filename).font(DaybookType.caption)
            }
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

private struct CoreClipboardRecordMappings: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var records: CoreClipboardRecords
    let busy: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookDivider()
            HStack { Text("clipboard.text.formal").font(DaybookType.title); Spacer(); button(.recordList) }
            ForEach(records.rows, id: \.input.reference) { row in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(row.input.record.metadata.title ?? "").font(DaybookType.body).textSelection(.enabled)
                    Text(row.input.reference.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    Text(row.input.reference.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    if !records.verified.contains(row.input.reference) { Text("clipboard.retention.unverified").font(DaybookType.caption) }
                    HStack {
                        button(.recordResolve, reference: row.input.reference)
                        button(.recordRetry, reference: row.input.reference)
                        button(.recordOpen, reference: row.input.reference).disabled(!records.verified.contains(row.input.reference))
                    }
                }
            }
            ForEach(records.pending.keys.filter { ref in !records.rows.contains { $0.input.reference == ref } }
                .sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString }, id: \.self) { ref in
                VStack(alignment: .leading) {
                    Text("clipboard.retention.uncertain").font(DaybookType.caption)
                    HStack { button(.recordResolve, reference: ref); button(.recordRetry, reference: ref) }
                }
            }
            if records.next != nil { button(.recordMore) }
        }.disabled(busy).accessibilityElement(children: .contain).accessibilityIdentifier("clipboard.text.mappings")
    }
    private func button(_ operation: CoreClipboardOperation, reference: CommitRequestRef? = nil) -> some View {
        Button(LocalizedStringKey("clipboard.retention.action." + operation.rawValue)) {
            workspace.invokeClipboard(operation, input: .init(request: reference))
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("clipboard." + operation.rawValue)
    }
}

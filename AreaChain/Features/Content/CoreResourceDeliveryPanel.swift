import ApplicationCore
import CoreContracts
import SwiftUI

/// 与查看/编辑共用原资源预览；按钮和完整命令走相同交付动作。
struct CoreResourceDeliveryPanel: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var delivery: CoreResourceDeliverySession
    let presentation: CoreResourcePresentation
    let source: ContentVersionRef
    @Environment(\.locale) private var locale
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                Button("image.delivery.action.copyOriginal") { invoke(.copyOriginal) }
                    .accessibilityIdentifier("image.delivery.copyOriginal")
                Button("image.delivery.action.exportOriginal") { invoke(.exportOriginal) }
                    .accessibilityIdentifier("image.delivery.exportOriginal")
                Button("image.delivery.action.copyReference") { invoke(.copyReference) }
                    .accessibilityIdentifier("image.delivery.copyReference")
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(delivery.isBusy)
            Text("image.delivery.scope").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(delivery.messageKey)).font(DaybookType.caption)
            if delivery.isBusy {
                Button("image.delivery.action.cancel") { invoke(.cancel) }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            ForEach(delivery.items.filter { $0.source == source }) { item in
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text(item.id.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    Text(LocalizedStringKey("image.delivery." + item.status.rawValue)).font(DaybookType.caption)
                    if let receipt = item.receipt {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(receipt.byteCount), countStyle: .file)).font(DaybookType.caption)
                    }
                    if let mediaType = item.mediaType { Text(mediaType).font(DaybookType.caption) }
                    if let encoding = item.encoding { encodingDescription(encoding) }
                    if let size = item.pixelSize {
                        Text(L10n.format("image.delivery.dimensions", locale: locale, size.width, size.height)).font(DaybookType.caption)
                    }
                    if case .file(let name) = item.target { Text("Exports/" + name).font(DaybookType.caption).textSelection(.enabled) }
                    if item.status == .conflicted {
                        Button("image.delivery.action.abandon") { invoke(.abandon, request: item.id) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(delivery.isBusy)
                    } else if item.status != .abandoned {
                        HStack {
                            Button("image.delivery.action.resolve") { invoke(.resolve, request: item.id) }
                            Button("image.delivery.action.retry") { invoke(.retry, request: item.id) }
                        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(delivery.isBusy || item.status == .preparing)
                    }
                }.accessibilityElement(children: .contain).accessibilityIdentifier("image.delivery.item." + item.id.uuidString)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("image.delivery.panel")
    }
    private func invoke(_ operation: CoreResourceDeliveryOperation, request: UUID? = nil) {
        workspace.invokeResourceDelivery(operation, input: .init(source: source, previewID: presentation.id,
            name: presentation.read?.content.filename, request: request))
    }
    @ViewBuilder private func encodingDescription(_ encoding: ImageOutputEncoding) -> some View {
        switch encoding {
        case .png: Text("image.delivery.png").font(DaybookType.caption)
        case .jpeg(let options):
            Text(L10n.format("image.delivery.jpeg", locale: locale, String(options.quality),
                "\(options.background.red),\(options.background.green),\(options.background.blue)"))
                .font(DaybookType.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

import ApplicationCore
import CoreContracts
import Domain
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
            if delivery.items.contains(where: { $0.id == delivery.activeRequest && $0.source == source }) {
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
                    CoreDeliveryRecoveryButtons(item: item, isBusy: delivery.isBusy) { invoke($0, request: item.id) }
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

private struct CoreDeliveryRecoveryButtons: View {
    let item: CoreResourceDeliveryItem
    let isBusy: Bool
    let invoke: (CoreResourceDeliveryOperation) -> Void

    var body: some View {
        HStack {
            if item.status == .conflicted { Button("image.delivery.action.abandon") { invoke(.abandon) } }
            else if item.status != .abandoned {
                Button("image.delivery.action.resolve") { invoke(.resolve) }
                Button("image.delivery.action.retry") { invoke(.retry) }
            }
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(isBusy || item.status == .preparing)
    }
}

struct CoreDocumentTableDeliveryControls: View {
    let session: CoreResourceDeliverySession
    let owner: DocumentOwner
    let invoke: (CoreResourceDeliveryOperation, UUID) -> Void

    var body: some View {
        ForEach(session.items.filter { $0.tableSource?.owner == owner }) { item in
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                if case .file(let name) = item.target { Text("Exports/" + name).textSelection(.enabled) }
                Text(item.id.uuidString).textSelection(.enabled)
                Text(LocalizedStringKey("image.delivery." + item.status.rawValue))
                if session.activeRequest == item.id {
                    Button("image.delivery.action.cancel") { invoke(.cancel, item.id) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                } else { CoreDeliveryRecoveryButtons(item: item, isBusy: session.isBusy) { invoke($0, item.id) } }
            }
            .font(DaybookType.caption)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("content.table.csv.delivery." + item.id.uuidString)
        }
    }
}

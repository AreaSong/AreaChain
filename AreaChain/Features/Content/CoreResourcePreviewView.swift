import ApplicationCore
import SwiftUI

/// 仅展示已核受管字节；PDF显示栅格页，没有链接执行或外部打开路径。
struct CoreResourcePreviewView: View {
    @Bindable var workspace: CoreWorkspaceSession
    let presentation: CoreResourcePresentation
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            if let read = presentation.read {
                Text(read.snapshot.metadata.name).font(DaybookType.title).textSelection(.enabled)
                Text(read.content.filename).font(DaybookType.caption).textSelection(.enabled)
                Text(ByteCountFormatter.string(fromByteCount: Int64(read.content.byteCount), countStyle: .file))
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                if !read.snapshot.metadata.notes.isEmpty { Text(read.snapshot.metadata.notes).font(DaybookType.body).textSelection(.enabled) }
            }
            if let key = presentation.errorKey {
                DaybookEmptyState(title: LocalizedStringKey(key), compact: true, alignment: .leading)
            } else if let visual = presentation.visual {
                visualContent(visual)
            } else {
                Text("resources.processing").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            }
        }
        .accessibilityIdentifier("resources.preview")
    }

    @ViewBuilder private func visualContent(_ visual: CoreResourceVisual) -> some View {
        switch visual {
        case .image(let image):
            Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel(Text("resources.preview.image"))
        case .pdf(let image, let page, let count):
            HStack(spacing: DaybookSpacing.sm) {
                Button("resources.preview.previous") { open(page - 1) }.disabled(page <= 1)
                Text(L10n.format("resources.preview.page", locale: locale, page, count)).font(DaybookType.caption)
                Button("resources.preview.next") { open(page + 1) }.disabled(page >= count)
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel(Text("resources.preview.pdf"))
        case .text(let text): Text(text).font(DaybookType.body).textSelection(.enabled)
        case .metadataOnly:
            Text(presentation.read?.bytes == nil ? "resources.preview.large" : "resources.preview.unsupported")
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func open(_ page: Int) {
        guard let read = presentation.read else { return }
        workspace.invokeResource(.open, input: .init(reference: .fixed(read.content.reference), page: page, previewID: presentation.id))
    }
}

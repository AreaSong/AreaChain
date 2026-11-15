import ApplicationCore
import CoreContracts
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
            ocrControls
            if let delivery = workspace.resourceDelivery, let source = fixedSource {
                CoreResourceDeliveryPanel(workspace: workspace, delivery: delivery, presentation: presentation, source: source)
            }
            if let images = workspace.imageEdits, let source = fixedSource, presentation.read?.content.mediaType.hasPrefix("image/") == true {
                CoreImageEditPanel(workspace: workspace, images: images, source: source, previewID: presentation.id)
            }
            if let key = presentation.errorKey {
                DaybookEmptyState(title: LocalizedStringKey(key), compact: true, alignment: .leading)
            } else if let visual = presentation.visual {
                visualContent(visual)
            } else {
                Text("resources.processing").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("resources.preview")
    }

    private var fixedSource: ContentVersionRef? {
        if let read = presentation.read { return read.content.reference }
        if case .fixed(let version) = presentation.reference { return version }
        return nil
    }

    @ViewBuilder private var ocrControls: some View {
        if let ocr = workspace.ocr, let source = fixedSource {
            HStack(spacing: DaybookSpacing.sm) {
                Button("ocr.recognizePage") {
                    workspace.invokeOCR(.recognize, input: .init(sources: [source], pages: .explicit([presentation.page]),
                        previewID: presentation.id))
                }
                Button("ocr.recognizeAll") {
                    workspace.invokeOCR(.recognize, input: .init(sources: [source], previewID: presentation.id))
                }
                Button("ocr.results") { workspace.invokeOCR(.results, input: .init(sources: [source], previewID: presentation.id)) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(ocr.isBusy)
            if ocr.visibleSource == source { CoreOCRResultsPanel(workspace: workspace, ocr: ocr, previewID: presentation.id) }
        }
    }

    @ViewBuilder private func visualContent(_ visual: CoreResourceVisual) -> some View {
        switch visual {
        case .image(let image):
            CoreResourceImageViewport(workspace: workspace, presentation: presentation, thumbnail: image)
        case .pdf(let image, let page, let count):
            HStack(spacing: DaybookSpacing.sm) {
                Button("resources.preview.previous") { open(page - 1) }.disabled(page <= 1)
                Text(L10n.format("resources.preview.page", locale: locale, page, count)).font(DaybookType.caption)
                Button("resources.preview.next") { open(page + 1) }.disabled(page >= count)
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel(Text("resources.preview.pdf"))
        case .text(let text): Text(text).font(DaybookType.body).textSelection(.enabled)
        case .metadataOnly:
            if presentation.read?.content.mediaType.hasPrefix("image/") == true {
                CoreResourceImageViewport(workspace: workspace, presentation: presentation, thumbnail: nil)
            } else {
                Text(presentation.read?.bytes == nil ? "resources.preview.large" : "resources.preview.unsupported")
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func open(_ page: Int) {
        guard let read = presentation.read else { return }
        workspace.invokeResource(.open, input: .init(reference: .fixed(read.content.reference), page: page, previewID: presentation.id))
    }
}

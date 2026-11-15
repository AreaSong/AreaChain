import AppKit
import SwiftUI

/// 资源预览的唯一图片视口；键盘和指针只在本视口命中时进入统一查看动作。
struct CoreResourceImageViewport: View {
    @Bindable var workspace: CoreWorkspaceSession
    let presentation: CoreResourcePresentation
    let thumbnail: CGImage?
    @Environment(\.locale) private var locale
    private var viewer: CoreResourceImageSession { workspace.imageViewer }
    private var input: CoreResourceImageViewInput {
        .init(previewID: presentation.id, source: presentation.read?.content.reference, galleryID: viewer.gallery?.id)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DaybookSpacing.sm) { transforms; navigation }
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) { transforms; navigation }
            }
            ZStack {
                DaybookPalette.fill.subtle
                if viewer.image == nil, let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().accessibilityHidden(true)
                }
                CoreResourceImageCanvas(image: viewer.image, orientation: viewer.imageOrientation, geometry: viewer.geometry,
                    label: L10n.string("resources.preview.image", locale: locale),
                    viewportChanged: { size, scale in
                        guard viewer.previewID == presentation.id else { return }
                        try? viewer.updateViewport(size: size, backingScale: scale)
                    }, perform: { operation, factor, anchor, delta in
                        var value = input; value.factor = factor; value.anchor = anchor; value.delta = delta
                        workspace.invokeImageView(operation, input: value)
                    })
            }
            .frame(height: DaybookMetrics.ImageViewer.viewportHeight)
            .clipped().clipShape(RoundedRectangle(cornerRadius: DaybookRadius.regular))
            Text(LocalizedStringKey(viewer.messageKey)).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .accessibilityIdentifier("image.viewer.feedback")
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("image.viewer.panel")
    }
    private var transforms: some View {
        HStack(spacing: DaybookSpacing.xs) {
            button(.fit)
            button(.actual)
            Button { zoom(0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .accessibilityLabel(Text("image.viewer.zoomOut")).accessibilityIdentifier("image.viewer.zoomOut")
            if let geometry = viewer.geometry {
                Text(String(format: "%.0f%%", geometry.scale * geometry.backingScale * 100))
                    .font(DaybookType.caption.monospacedDigit()).accessibilityIdentifier("image.viewer.scale")
            }
            Button { zoom(2) } label: { Image(systemName: "plus.magnifyingglass") }
                .accessibilityLabel(Text("image.viewer.zoomIn")).accessibilityIdentifier("image.viewer.zoomIn")
            button(.rotate)
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(viewer.image == nil)
    }
    private var navigation: some View {
        HStack(spacing: DaybookSpacing.xs) {
            button(.previous).disabled(!viewer.canGoPrevious)
            button(.next).disabled(!viewer.canGoNext)
        }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(workspace.imageNavigationWork != nil)
    }
    private func button(_ operation: CoreResourceImageViewOperation) -> some View {
        Button(LocalizedStringKey("image.viewer." + operation.rawValue)) { workspace.invokeImageView(operation, input: input) }
            .accessibilityIdentifier("image.viewer." + operation.rawValue)
    }
    private func zoom(_ factor: CGFloat) {
        var value = input; value.factor = factor; workspace.invokeImageView(.zoom, input: value)
    }
}

private struct CoreResourceImageCanvas: NSViewRepresentable {
    let image: CGImage?
    let orientation: UInt32
    let geometry: CoreResourceImageViewerState?
    let label: String
    let viewportChanged: (CGSize, CGFloat) -> Void
    let perform: (CoreResourceImageViewOperation, CGFloat, CGPoint?, CGSize) -> Void
    func makeNSView(context: Context) -> CoreResourceImageCanvasView { .init() }
    func updateNSView(_ view: CoreResourceImageCanvasView, context: Context) {
        view.image = image; view.imageOrientation = orientation; view.geometry = geometry
        view.viewportChanged = viewportChanged; view.perform = perform
        view.setAccessibilityLabel(label); view.needsDisplay = true; view.publishViewport()
    }
    static func dismantleNSView(_ view: CoreResourceImageCanvasView, coordinator: ()) {
        view.viewportChanged = nil; view.perform = nil
    }
}

final class CoreResourceImageCanvasView: NSView {
    var image: CGImage?
    var imageOrientation: UInt32 = 1
    var geometry: CoreResourceImageViewerState?
    var viewportChanged: ((CGSize, CGFloat) -> Void)?
    var perform: ((CoreResourceImageViewOperation, CGFloat, CGPoint?, CGSize) -> Void)?
    private var dragPoint: CGPoint?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityIdentifier("image.viewer.canvas")
    }
    required init?(coder: NSCoder) { nil }
    override func layout() { super.layout(); publishViewport() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); publishViewport() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); publishViewport() }
    func publishViewport() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        let size = bounds.size, scale = window.backingScaleFactor
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, self.window === window, self.bounds.size == size else { return }
            self.viewportChanged?(size, scale)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let image, let geometry, let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: bounds.midX + geometry.panOffset.width, yBy: bounds.midY + geometry.panOffset.height)
        transform.rotate(byDegrees: CGFloat(geometry.quarterTurns) * 90); transform.concat()
        let orientation = NSAffineTransform()
        orientation.transformStruct = imageOrientationTransform
        orientation.concat()
        context.imageInterpolation = geometry.mode == .actual ? .none : .high
        let size = CGSize(width: CGFloat(image.width) * geometry.scale, height: CGFloat(image.height) * geometry.scale)
        NSImage(cgImage: image, size: .init(width: image.width, height: image.height))
            .draw(in: .init(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        context.restoreGraphicsState()
    }
    private var imageOrientationTransform: NSAffineTransformStruct {
        // EXIF只投影原编码像素；镜像与旋转不经过8bit中间栅格。
        switch imageOrientation {
        case 2: .init(m11: -1, m12: 0, m21: 0, m22: 1, tX: 0, tY: 0)
        case 3: .init(m11: -1, m12: 0, m21: 0, m22: -1, tX: 0, tY: 0)
        case 4: .init(m11: 1, m12: 0, m21: 0, m22: -1, tX: 0, tY: 0)
        case 5: .init(m11: 0, m12: 1, m21: 1, m22: 0, tX: 0, tY: 0)
        case 6: .init(m11: 0, m12: 1, m21: -1, m22: 0, tX: 0, tY: 0)
        case 7: .init(m11: 0, m12: -1, m21: -1, m22: 0, tX: 0, tY: 0)
        case 8: .init(m11: 0, m12: -1, m21: 1, m22: 0, tX: 0, tY: 0)
        default: .init(m11: 1, m12: 0, m21: 0, m22: 1, tX: 0, tY: 0)
        }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self); dragPoint = convert(event.locationInWindow, from: nil)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let previous = dragPoint { perform?(.pan, 1, nil, .init(width: point.x - previous.x, height: point.y - previous.y)) }
        dragPoint = point
    }
    override func mouseUp(with event: NSEvent) { dragPoint = nil }
    override func magnify(with event: NSEvent) {
        guard window?.firstResponder === self else { super.magnify(with: event); return }
        perform?(.zoom, exp(event.magnification), convert(event.locationInWindow, from: nil), .zero)
    }
    override func scrollWheel(with event: NSEvent) {
        guard window?.firstResponder === self else { super.scrollWheel(with: event); return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            perform?(.zoom, exp(event.scrollingDeltaY / 100), convert(event.locationInWindow, from: nil), .zero)
        } else { perform?(.pan, 1, nil, .init(width: event.scrollingDeltaX, height: event.scrollingDeltaY)) }
    }
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { super.keyDown(with: event); return }
        switch event.charactersIgnoringModifiers {
        case "f": perform?(.fit, 1, nil, .zero)
        case "1": perform?(.actual, 1, nil, .zero)
        case "+", "=": perform?(.zoom, 2, nil, .zero)
        case "-": perform?(.zoom, 0.5, nil, .zero)
        case "r": perform?(.rotate, 1, nil, .zero)
        default:
            if event.keyCode == 123 { perform?(.previous, 1, nil, .zero) }
            else if event.keyCode == 124 { perform?(.next, 1, nil, .zero) }
            else { super.keyDown(with: event) }
        }
    }
}

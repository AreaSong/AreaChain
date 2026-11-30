import AppKit
import SwiftUI

/// 拖动剪贴板只载本工作台的临时 token，源视图可区分取消和已交给目的地的拖放。
struct CoreQuadrantDragHandle: NSViewRepresentable {
    let begin: () -> CoreQuadrantDrag?
    let end: (UUID) -> Void

    func makeNSView(context: Context) -> Grip {
        let view = Grip()
        view.setAccessibilityElement(true)
        view.setAccessibilityIdentifier("core.quadrant.drag-handle")
        view.setAccessibilityRole(.button)
        return view
    }

    func updateNSView(_ view: Grip, context: Context) {
        view.begin = begin; view.end = end
        view.setAccessibilityLabel(L10n.string("core.quadrant.drag", locale: context.environment.locale))
    }

    final class Grip: NSView, NSDraggingSource {
        var begin: () -> CoreQuadrantDrag? = { nil }
        var end: (UUID) -> Void = { _ in }
        private var active: UUID?
        private var finish: ((UUID) -> Void)?
        private(set) var lastOperation: NSDragOperation?

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)?.draw(in: bounds.insetBy(dx: 3, dy: 4))
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            guard active == nil, let drag = begin() else { return }
            let item = NSPasteboardItem()
            item.setData(drag.bytes, forType: .init(CoreQuadrantDrag.type.identifier))
            let representation = NSDraggingItem(pasteboardWriter: item)
            representation.setDraggingFrame(bounds, contents: NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil))
            lastOperation = nil
            active = drag.token; finish = end
            beginDraggingSession(with: [representation], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = false
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            guard let token = active else { return }
            lastOperation = operation
            active = nil
            let callback = finish; finish = nil
            callback?(token)
        }
    }
}

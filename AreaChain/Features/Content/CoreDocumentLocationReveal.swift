import AppKit
import CoreContracts
import SwiftUI

/// 只显露已由端口验证的位置；局部祖先链同时处理预览纵向和表格横向clip。
struct CoreDocumentLocationReveal: NSViewRepresentable {
    let requestID: UUID
    var topOnly = false

    static func identifier(_ requestID: UUID) -> String { "syntax.content.location." + requestID.uuidString }

    static func cellIdentifier(_ editor: UUID, block: BodyBlockID, row: TableRowID, column: TableColumnID) -> String {
        ["syntax.content.cell", editor.uuidString, block.rawValue.uuidString, row.rawValue.uuidString, column.rawValue.uuidString].joined(separator: ".")
    }

    func makeNSView(context: Context) -> RevealView {
        let view = RevealView()
        view.setAccessibilityElement(false)
        configure(view)
        return view
    }
    func updateNSView(_ view: RevealView, context: Context) { configure(view) }
    static func dismantleNSView(_ view: RevealView, coordinator: ()) { view.active = false }

    private func configure(_ view: RevealView) {
        view.identifier = .init(Self.identifier(requestID))
        view.prepare(requestID, topOnly: topOnly)
    }

    final class RevealView: NSView {
        var requestID: UUID?
        var topOnly = false
        var active = true
        var revealed = false
        private var queued = false
        private var lastAttempt: [CGRect]?
        func prepare(_ request: UUID, topOnly: Bool) {
            if requestID != request || self.topOnly != topOnly {
                requestID = request; self.topOnly = topOnly; revealed = false; lastAttempt = nil
            }
            schedule()
        }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); schedule() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); schedule() }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); schedule() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); schedule() }
        override func layout() { super.layout(); schedule() }

        func schedule() {
            guard active, !revealed, !queued else { return }
            queued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.queued = false
                self.revealIfReady()
            }
        }

        private func revealIfReady() {
            guard active, !revealed, window != nil else { return }
            window?.contentView?.layoutSubtreeIfNeeded()
            guard !bounds.isEmpty else { return }
            var scrolls: [NSScrollView] = []
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? NSScrollView { scrolls.append(scroll) }
                ancestor = view.superview
            }
            guard let outer = scrolls.last,
                  scrolls.allSatisfy({ !$0.contentView.bounds.isEmpty && $0.documentView?.bounds.isEmpty == false &&
                      $0.documentView?.frame.isEmpty == false }) else { return }
            var target = bounds
            if topOnly || target.height > outer.contentView.bounds.height {
                target.size.height = min(target.height, DaybookMetrics.inputHeight)
            }
            // 内层横向内容可以在外层横向范围外；各轴仅由实际所属clip核对extent。
            for scroll in scrolls {
                guard let document = scroll.documentView else { return }
                let rect = convert(target, to: document), extent = document.bounds.insetBy(dx: -1, dy: -1)
                if scroll === outer {
                    guard rect.minY >= extent.minY, rect.maxY <= extent.maxY else { return }
                } else {
                    guard rect.minX >= extent.minX, rect.maxX <= extent.maxX else { return }
                }
            }
            if isVisible(target, in: scrolls) { revealed = true; return }
            let geometry = [bounds, frame] + scrolls.flatMap { scroll in
                [scroll.contentView.bounds, scroll.documentView!.bounds, scroll.documentView!.frame,
                 convert(target, to: scroll.documentView!)]
            }
            guard geometry != lastAttempt else { return }
            lastAttempt = geometry
            // 先解决外层纵向位置，再显露内层横向格；只在真实显露后消费这次导航。
            for scroll in scrolls.reversed() {
                guard let document = scroll.documentView else { continue }
                _ = document.scrollToVisible(convert(target, to: document))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            if isVisible(target, in: scrolls) { revealed = true }
        }

        private func isVisible(_ target: CGRect, in scrolls: [NSScrollView]) -> Bool {
            let visible = target.intersection(visibleRect)
            let width = min(target.width, scrolls.map { $0.contentView.bounds.width }.min() ?? 0)
            let height = min(target.height, scrolls.map { $0.contentView.bounds.height }.min() ?? 0)
            return width > 0 && height > 0 && visible.width >= width - 1 && visible.height >= height - 1

        }
    }
}

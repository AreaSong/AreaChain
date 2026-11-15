import CoreContracts
import CoreGraphics
import Domain
import Foundation

enum CoreResourceImageViewerError: Error, Equatable { case invalidGeometry, invalidScale }
enum CoreResourceImageViewerMode: Equatable, Sendable { case fit, actual, custom }

/// 几何均为当前查看实例的逻辑点；scale是逻辑点/归一图像pixel，绝不生成编辑操作。
struct CoreResourceImageViewerState: Equatable, Sendable {
    let source: ContentVersionRef
    let pixelSize: ImagePixelSize
    private(set) var viewportSize: CGSize
    private(set) var backingScale: CGFloat
    private(set) var mode: CoreResourceImageViewerMode = .fit
    private(set) var scale: CGFloat = 1
    private(set) var panOffset: CGSize = .zero
    private(set) var quarterTurns = 0

    init(source: ContentVersionRef, pixelSize: ImagePixelSize, viewportSize: CGSize, backingScale: CGFloat) throws {
        try Self.validateViewport(viewportSize, backingScale: backingScale)
        self.source = source; self.pixelSize = pixelSize; self.viewportSize = viewportSize; self.backingScale = backingScale
        try fit()
    }
    var rotatedPixelSize: CGSize {
        quarterTurns % 2 == 0 ? .init(width: pixelSize.width, height: pixelSize.height) : .init(width: pixelSize.height, height: pixelSize.width)
    }
    var unrotatedDisplaySize: CGSize { .init(width: CGFloat(pixelSize.width) * scale, height: CGFloat(pixelSize.height) * scale) }
    var displayedSize: CGSize { .init(width: rotatedPixelSize.width * scale, height: rotatedPixelSize.height * scale) }
    var imageFrame: CGRect {
        .init(x: viewportSize.width / 2 + panOffset.width - displayedSize.width / 2,
            y: viewportSize.height / 2 + panOffset.height - displayedSize.height / 2,
            width: displayedSize.width, height: displayedSize.height)
    }
    var backingPixelsPerImagePixel: CGFloat { scale * backingScale }

    mutating func fit() throws {
        let value = min(viewportSize.width / rotatedPixelSize.width, viewportSize.height / rotatedPixelSize.height)
        scale = try checkedScale(value); mode = .fit; panOffset = .zero
    }
    mutating func actualSize() throws {
        scale = try checkedScale(1 / backingScale); mode = .actual; panOffset = .zero
    }
    mutating func zoom(by factor: CGFloat, anchor: CGPoint? = nil) throws {
        guard factor.isFinite, factor > 0 else { throw CoreResourceImageViewerError.invalidScale }
        let point = anchor ?? .init(x: viewportSize.width / 2, y: viewportSize.height / 2)
        guard point.x.isFinite, point.y.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        let nextScale = try checkedScale(scale * factor)
        let dx = (point.x - viewportSize.width / 2 - panOffset.width) / scale
        let dy = (point.y - viewportSize.height / 2 - panOffset.height) / scale
        let nextPan = CGSize(width: point.x - viewportSize.width / 2 - dx * nextScale,
                             height: point.y - viewportSize.height / 2 - dy * nextScale)
        var next = self; next.scale = nextScale; next.mode = .custom
        next.panOffset = try next.clamped(nextPan)
        self = next
    }
    mutating func pan(by delta: CGSize) throws {
        guard delta.width.isFinite, delta.height.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        panOffset = try clamped(.init(width: panOffset.width + delta.width, height: panOffset.height + delta.height))
    }
    mutating func rotateClockwise() throws {
        var next = self; next.quarterTurns = (quarterTurns + 1) % 4
        if mode == .fit { try next.fit() }
        else { next.panOffset = try next.clamped(.init(width: -panOffset.height, height: panOffset.width)) }
        self = next
    }
    mutating func updateViewport(size: CGSize, backingScale: CGFloat) throws {
        try Self.validateViewport(size, backingScale: backingScale)
        var next = self; next.viewportSize = size; next.backingScale = backingScale
        switch mode {
        case .fit: try next.fit()
        case .actual, .custom:
            let nextScale = try next.checkedScale(scale * self.backingScale / backingScale)
            next.scale = nextScale
            next.panOffset = try next.clamped(.init(width: panOffset.width * nextScale / scale, height: panOffset.height * nextScale / scale))
        }
        self = next
    }
    func imagePoint(at viewportPoint: CGPoint) throws -> CGPoint {
        guard viewportPoint.x.isFinite, viewportPoint.y.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        let point = CGPoint(x: (viewportPoint.x - imageFrame.minX) / scale, y: (viewportPoint.y - imageFrame.minY) / scale)
        let width = CGFloat(pixelSize.width), height = CGFloat(pixelSize.height), result: CGPoint
        switch quarterTurns {
        case 1: result = .init(x: point.y, y: height - point.x)
        case 2: result = .init(x: width - point.x, y: height - point.y)
        case 3: result = .init(x: width - point.y, y: point.x)
        default: result = point
        }
        guard result.x.isFinite, result.y.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        return result
    }
    func viewportPoint(for imagePoint: CGPoint) throws -> CGPoint {
        guard imagePoint.x.isFinite, imagePoint.y.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        let width = CGFloat(pixelSize.width), height = CGFloat(pixelSize.height), point: CGPoint
        switch quarterTurns {
        case 1: point = .init(x: height - imagePoint.y, y: imagePoint.x)
        case 2: point = .init(x: width - imagePoint.x, y: height - imagePoint.y)
        case 3: point = .init(x: imagePoint.y, y: width - imagePoint.x)
        default: point = imagePoint
        }
        let result = CGPoint(x: imageFrame.minX + point.x * scale, y: imageFrame.minY + point.y * scale)
        guard result.x.isFinite, result.y.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        return result
    }
    private func clamped(_ offset: CGSize) throws -> CGSize {
        guard offset.width.isFinite, offset.height.isFinite else { throw CoreResourceImageViewerError.invalidGeometry }
        let x = max(0, (displayedSize.width - viewportSize.width) / 2), y = max(0, (displayedSize.height - viewportSize.height) / 2)
        return .init(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }
    private func checkedScale(_ value: CGFloat) throws -> CGFloat {
        let width = rotatedPixelSize.width * value, height = rotatedPixelSize.height * value
        guard value.isFinite, value > 0, width.isFinite, width > 0, height.isFinite, height > 0,
              (value * backingScale).isFinite, value * backingScale > 0 else { throw CoreResourceImageViewerError.invalidScale }
        return value
    }
    private static func validateViewport(_ size: CGSize, backingScale: CGFloat) throws {
        guard size.width.isFinite, size.width > 0, size.height.isFinite, size.height > 0,
              backingScale.isFinite, backingScale > 0 else { throw CoreResourceImageViewerError.invalidGeometry }
    }
}

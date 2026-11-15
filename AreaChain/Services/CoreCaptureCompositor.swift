import CoreGraphics
import Foundation

struct CoreCaptureSurfaceImage: @unchecked Sendable {
    let surface: CoreCaptureSurface
    let image: CGImage
}

/// surface保留整屏事实；captureBounds是图像实际覆盖的全局左上屏幕点，不能把小图伪装成另一个display。
struct CoreCaptureClippedSurfaceImage: @unchecked Sendable {
    let surface: CoreCaptureSurface
    let captureBounds: CGRect
    let image: CGImage
}

/// identity window与实际capturable content分开；contentRect原点不当作outerframe偏移。
struct CoreCaptureWindowContentImage: @unchecked Sendable {
    let window: CoreCaptureWindow
    let contentRect: CGRect
    let nativeScale: Double
    let image: CGImage
}

/// 共同canvas采用最高实际源密度；低密度按记录的比例重采样，不称为新增原生细节。
struct CoreCaptureCompositor: Sendable {
    func compose(region: CGRect, sources: [CoreCaptureSurfaceImage], limits: CoreCaptureLimits,
                 capturedAt: Date = .now) throws -> CoreCapturePixels {
        try compose(region: region, clippedSources: sources.map {
            .init(surface: $0.surface, captureBounds: $0.surface.bounds, image: $0.image)
        }, limits: limits, capturedAt: capturedAt)
    }

    func compose(region: CGRect, clippedSources: [CoreCaptureClippedSurfaceImage], limits: CoreCaptureLimits,
                 capturedAt: Date = .now) throws -> CoreCapturePixels {
        guard valid(region), !clippedSources.isEmpty,
              Set(clippedSources.map { $0.surface.id }).count == clippedSources.count else { throw CoreCaptureError.invalidTarget }
        let relevant = clippedSources.filter { $0.surface.bounds.intersects(region) }
        guard !relevant.isEmpty else { throw CoreCaptureError.targetUnavailable }
        let scales = try relevant.map { try validate($0, region: region) }
        let density = scales.map { max($0.width, $0.height) }.max() ?? 0
        guard let width = Int(exactly: ceil(region.width * density)), let height = Int(exactly: ceil(region.height * density)) else {
            throw CoreCaptureError.budget
        }
        try limits.validate(width: width, height: height)
        let (rowBytes, overflow) = width.multipliedReportingOverflow(by: 4)
        guard !overflow, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CoreCaptureError.budget }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height)); context.interpolationQuality = .none
        let pieces = zip(relevant, scales).map { source, scale in
            draw(source, scale: scale, region: region, density: density, height: height, context: context)
        }
        guard let image = context.makeImage() else { throw CoreCaptureError.invalidResult }
        return .init(id: UUID(), image: image, capturedAt: capturedAt, outputPixelsPerPoint: density, pieces: pieces)
    }

    func compose(windowContent source: CoreCaptureWindowContentImage, limits: CoreCaptureLimits,
                 capturedAt: Date = .now) throws -> CoreCapturePixels {
        guard valid(source.contentRect), source.nativeScale.isFinite, source.nativeScale > 0 else { throw CoreCaptureError.invalidResult }
        let span = CGSize(width: source.contentRect.width * source.nativeScale, height: source.contentRect.height * source.nativeScale)
        guard span.width.isFinite, span.height.isFinite, let width = Int(exactly: ceil(span.width)),
              let height = Int(exactly: ceil(span.height)) else { throw CoreCaptureError.budget }
        try limits.validate(width: width, height: height)
        guard source.image.width == width, source.image.height == height else { throw CoreCaptureError.invalidResult }
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (_, sizeOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !rowOverflow, !sizeOverflow, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CoreCaptureError.budget
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height)); context.interpolationQuality = .none
        let drawn = CGRect(x: 0, y: Double(height) - span.height, width: span.width, height: span.height)
        context.clip(to: drawn); context.draw(source.image, in: drawn)
        guard let image = context.makeImage() else { throw CoreCaptureError.invalidResult }
        let rect = CGRect(origin: .zero, size: span)
        let piece = CoreCapturePixelPiece(nativeID: source.window.id, isWindow: true, coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: rect, outputRect: rect, transform: .identity, sourceScaleX: source.nativeScale, sourceScaleY: source.nativeScale)
        return .init(id: UUID(), image: image, capturedAt: capturedAt, outputPixelsPerPoint: source.nativeScale, pieces: [piece])
    }

    private func validate(_ source: CoreCaptureClippedSurfaceImage, region: CGRect) throws -> CGSize {
        let surface = source.surface, captured = source.captureBounds
        guard valid(surface.bounds), valid(captured), surface.pixelWidth > 0, surface.pixelHeight > 0,
              surface.bounds.contains(captured), captured.contains(region.intersection(surface.bounds)) else {
            throw CoreCaptureError.invalidResult
        }
        let scale = CGSize(width: Double(surface.pixelWidth) / surface.bounds.width, height: Double(surface.pixelHeight) / surface.bounds.height)
        guard scale.width.isFinite, scale.height.isFinite, scale.width > 0, scale.height > 0,
              let width = Int(exactly: ceil(captured.width * scale.width)), let height = Int(exactly: ceil(captured.height * scale.height)),
              source.image.width == width, source.image.height == height else { throw CoreCaptureError.invalidResult }
        return scale
    }

    private func draw(_ source: CoreCaptureClippedSurfaceImage, scale: CGSize, region: CGRect,
                      density: Double, height: Int, context: CGContext) -> CoreCapturePixelPiece {
        let frame = source.surface.bounds, intersection = region.intersection(frame), captured = source.captureBounds
        let crop = CGRect(x: (intersection.minX - frame.minX) * scale.width, y: (intersection.minY - frame.minY) * scale.height,
            width: intersection.width * scale.width, height: intersection.height * scale.height)
        let output = CGRect(x: (intersection.minX - region.minX) * density, y: (intersection.minY - region.minY) * density,
            width: intersection.width * density, height: intersection.height * density)
        let transform = CGAffineTransform(a: density / scale.width, b: 0, c: 0, d: density / scale.height,
            tx: output.minX - crop.minX * density / scale.width, ty: output.minY - crop.minY * density / scale.height)
        let whole = CGRect(x: (captured.minX - region.minX) * density, y: Double(height) - (captured.maxY - region.minY) * density,
            width: captured.width * density, height: captured.height * density)
        context.saveGState()
        context.clip(to: CGRect(x: output.minX, y: Double(height) - output.maxY, width: output.width, height: output.height))
        context.draw(source.image, in: whole); context.restoreGState()
        return .init(nativeID: source.surface.id, isWindow: false, coordinateSpace: .sourcePixelsTopLeft, sourceRect: crop, outputRect: output,
            transform: transform, sourceScaleX: scale.width, sourceScaleY: scale.height)
    }
    private func valid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.maxX, rect.maxY, rect.width, rect.height].allSatisfy(\.isFinite) && rect.size.width > 0 && rect.size.height > 0
    }
}

import CoreGraphics
import Foundation

struct CoreCaptureSurfaceImage: @unchecked Sendable {
    let surface: CoreCaptureSurface
    let image: CGImage
}

/// 共同canvas采用最高实际源密度；低密度按记录的比例重采样，不称为新增原生细节。
struct CoreCaptureCompositor: Sendable {
    func compose(region: CGRect, sources: [CoreCaptureSurfaceImage], limits: CoreCaptureLimits,
                 capturedAt: Date = .now) throws -> CoreCapturePixels {
        guard valid(region), !sources.isEmpty, Set(sources.map { $0.surface.id }).count == sources.count else {
            throw CoreCaptureError.invalidTarget
        }
        let relevant = sources.filter { $0.surface.bounds.intersects(region) }
        guard !relevant.isEmpty else { throw CoreCaptureError.targetUnavailable }
        var density: Double = 0
        for source in relevant {
            guard valid(source.surface.bounds), source.image.width == source.surface.pixelWidth,
                  source.image.height == source.surface.pixelHeight else { throw CoreCaptureError.invalidResult }
            let scale = max(Double(source.image.width) / source.surface.bounds.width,
                Double(source.image.height) / source.surface.bounds.height)
            guard scale.isFinite, scale > 0 else { throw CoreCaptureError.invalidTarget }
            density = max(density, scale)
        }
        guard let width = Int(exactly: ceil(region.width * density)), let height = Int(exactly: ceil(region.height * density)) else {
            throw CoreCaptureError.budget
        }
        try limits.validate(width: width, height: height)
        let (rowBytes, overflow) = width.multipliedReportingOverflow(by: 4)
        guard !overflow, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CoreCaptureError.budget }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        var pieces: [CoreCapturePixelPiece] = []
        for source in relevant {
            let frame = source.surface.bounds, intersection = region.intersection(frame)
            let x = Double(source.image.width) / frame.width, y = Double(source.image.height) / frame.height
            let crop = CGRect(x: (intersection.minX - frame.minX) * x, y: (intersection.minY - frame.minY) * y,
                width: intersection.width * x, height: intersection.height * y)
            let output = CGRect(x: (intersection.minX - region.minX) * density, y: (intersection.minY - region.minY) * density,
                width: intersection.width * density, height: intersection.height * density)
            let transform = CGAffineTransform(a: density / x, b: 0, c: 0, d: density / y,
                tx: output.minX - crop.minX * density / x, ty: output.minY - crop.minY * density / y)
            let whole = CGRect(x: (frame.minX - region.minX) * density, y: Double(height) - (frame.maxY - region.minY) * density,
                width: frame.width * density, height: frame.height * density)
            context.saveGState()
            context.clip(to: CGRect(x: output.minX, y: Double(height) - output.maxY, width: output.width, height: output.height))
            context.draw(source.image, in: whole); context.restoreGState()
            pieces.append(.init(nativeID: source.surface.id, isWindow: false, coordinateSpace: .sourcePixelsTopLeft, sourceRect: crop, outputRect: output,
                transform: transform, sourceScaleX: x, sourceScaleY: y))
        }
        guard let image = context.makeImage() else { throw CoreCaptureError.invalidResult }
        return .init(id: UUID(), image: image, capturedAt: capturedAt, outputPixelsPerPoint: density, pieces: pieces)
    }
    private func valid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.maxX, rect.maxY, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width > 0 && rect.height > 0
    }
}

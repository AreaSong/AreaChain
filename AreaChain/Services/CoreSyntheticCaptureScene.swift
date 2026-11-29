import CoreGraphics
import CoreText
import Foundation

/// 隔离QA的自绘来源；数值ID只在此注入目录内有效，不会解释成系统窗口权限。
struct CoreSyntheticCaptureScene: Sendable {
    let displays: [CoreCaptureSurface] = [
        .init(id: 1, bounds: CGRect(x: -800, y: -100, width: 800, height: 450), pixelWidth: 800, pixelHeight: 450, generation: UUID()),
        .init(id: 2, bounds: CGRect(x: 20, y: -100, width: 800, height: 450), pixelWidth: 1600, pixelHeight: 900, generation: UUID())
    ]
    let window = CoreCaptureWindow(id: 500, processID: 0, bounds: CGRect(x: -700, y: 0, width: 800, height: 450), generation: UUID())
    static let defaultLimits = CoreCaptureLimits(maximumPixels: 24_000_000, maximumDimension: 12000)
    let limits = CoreSyntheticCaptureScene.defaultLimits
    var targets: [CoreCaptureTarget] {
        displays.map(CoreCaptureTarget.display) + [.window(window), .region(bounds: CGRect(x: -800, y: -100, width: 1620, height: 450), surfaces: displays)]
    }
    func provider() -> CoreSyntheticCaptureProvider {
        .init(displays: displays, windows: [window]) { request in
            switch request.target {
            case .display(let source):
                let image = try Self.image(width: source.pixelWidth, height: source.pixelHeight, text: "SYNTHETIC CAPTURE ALPHA")
                return [Self.frame(image, id: source.id, isWindow: false, bounds: source.bounds)]
            case .window(let source):
                let image = try Self.image(width: 800, height: 450, text: "SYNTHETIC WINDOW ONLY")
                return [Self.frame(image, id: source.id, isWindow: true, bounds: source.bounds)]
            case .region(let region, let sources):
                let images = try sources.map { source in
                    CoreCaptureSurfaceImage(surface: source, image: try Self.image(width: source.pixelWidth,
                        height: source.pixelHeight, text: source.id == 1 ? "SYNTHETIC CAPTURE ALPHA" : "SYNTHETIC CAPTURE BETA"))
                }
                return [try CoreCaptureCompositor().compose(region: region, sources: images, limits: limits)]
            }
        }
    }
    private static func frame(_ image: CGImage, id: UInt32, isWindow: Bool, bounds: CGRect) -> CoreCapturePixels {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let piece = CoreCapturePixelPiece(nativeID: id, isWindow: isWindow, coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: rect, outputRect: rect, transform: .identity,
            sourceScaleX: Double(image.width) / bounds.width, sourceScaleY: Double(image.height) / bounds.height)
        return .init(id: UUID(), image: image, capturedAt: .now,
            outputPixelsPerPoint: max(piece.sourceScaleX, piece.sourceScaleY), pieces: [piece])
    }
    private static func image(width: Int, height: Int, text: String) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CoreCaptureError.budget }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, CGFloat(width) / 32, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]))
        context.textPosition = CGPoint(x: 24, y: height / 2); CTLineDraw(line, context)
        guard let image = context.makeImage() else { throw CoreCaptureError.invalidResult }; return image
    }
}

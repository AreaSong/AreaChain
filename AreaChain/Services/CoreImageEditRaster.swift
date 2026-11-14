import CoreGraphics
import CoreText
import Domain
import Foundation

/// 内存工作像素明确为sRGB、8位、RGBA预乘alpha；它不是文件编码或保存策略。
struct CoreImageEditRaster {
    let width: Int
    let height: Int
    var bytes: [UInt8]
    static let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(width: Int, height: Int) throws {
        let (row, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (count, overflow) = row.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !rowOverflow, !overflow else { throw CoreImageEditError.budget }
        self.width = width; self.height = height; bytes = .init(repeating: 0, count: count)
    }
    init(image: CGImage) throws {
        try self.init(width: image.width, height: image.height)
        let width = image.width, height = image.height
        try drawing { context in
            context.setBlendMode(.copy); context.interpolationQuality = .none
            context.draw(image, in: .init(x: 0, y: 0, width: width, height: height))
        }
    }
    func image() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: Self.colorSpace, bitmapInfo: .init(rawValue: Self.bitmapInfo), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent) else { throw CoreImageEditError.renderingFailed }
        return image
    }
    func cropped(_ rect: ImagePixelRect) throws -> Self {
        var output = try Self(width: rect.width, height: rect.height)
        for y in 0..<rect.height {
            try Task.checkCancellation()
            let source = ((rect.y + y) * width + rect.x) * 4, target = y * rect.width * 4
            output.bytes.replaceSubrange(target..<(target + rect.width * 4), with: bytes[source..<(source + rect.width * 4)])
        }
        return output
    }
    func oriented(_ orientation: UInt32) throws -> Self {
        guard (1...8).contains(orientation) else { throw CoreImageEditError.unsupportedOrientation }
        if orientation == 1 { return self }
        let swap = orientation >= 5
        var output = try Self(width: swap ? height : width, height: swap ? width : height)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let target: (Int, Int)
                switch orientation {
                case 2: target = (width - 1 - x, y)
                case 3: target = (width - 1 - x, height - 1 - y)
                case 4: target = (x, height - 1 - y)
                case 5: target = (y, x)
                case 6: target = (height - 1 - y, x)
                case 7: target = (height - 1 - y, width - 1 - x)
                default: target = (y, width - 1 - x)
                }
                let from = (y * width + x) * 4, to = (target.1 * output.width + target.0) * 4
                output.bytes.replaceSubrange(to..<(to + 4), with: bytes[from..<(from + 4)])
            }
        }
        return output
    }
    mutating func redact(_ operation: ImageOpaqueRedaction) throws {
        let rect = operation.rect
        for y in rect.y..<(rect.y + rect.height) {
            try Task.checkCancellation()
            for x in rect.x..<(rect.x + rect.width) {
                let index = (y * width + x) * 4
                bytes[index] = operation.red; bytes[index + 1] = operation.green
                bytes[index + 2] = operation.blue; bytes[index + 3] = 255
            }
        }
    }
    mutating func arrow(_ operation: ImageArrowOverlay) throws {
        let height = Double(height)
        try drawing { context in
            let start = CGPoint(x: operation.start.x, y: height - operation.start.y)
            let end = CGPoint(x: operation.end.x, y: height - operation.end.y)
            let distance = hypot(end.x - start.x, end.y - start.y)
            let ux = (end.x - start.x) / distance, uy = (end.y - start.y) / distance
            let base = CGPoint(x: end.x - ux * operation.headLength, y: end.y - uy * operation.headLength)
            context.setStrokeColor(Self.color(operation.color)); context.setFillColor(Self.color(operation.color))
            context.setLineWidth(operation.strokeWidth); context.setLineCap(.butt)
            context.move(to: start); context.addLine(to: base); context.strokePath()
            context.move(to: end)
            context.addLine(to: .init(x: base.x - uy * operation.headWidth / 2, y: base.y + ux * operation.headWidth / 2))
            context.addLine(to: .init(x: base.x + uy * operation.headWidth / 2, y: base.y - ux * operation.headWidth / 2))
            context.closePath(); context.fillPath()
        }
    }
    mutating func text(_ operation: ImageTextOverlay) throws -> [String] {
        let font = CTFontCreateWithName(operation.fontPostScriptName as CFString, operation.fontSize, nil)
        guard CTFontCopyPostScriptName(font) as String == operation.fontPostScriptName else { throw CoreImageEditError.fontUnavailable }
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: Self.color(operation.color)] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, operation.text as CFString, attributes) else { throw CoreImageEditError.renderingFailed }
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let rect = operation.rect
        let path = CGPath(rect: .init(x: rect.x, y: height - rect.y - rect.height, width: rect.width, height: rect.height), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, .init(location: 0, length: operation.text.utf16.count), path, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        guard visible.location == 0, visible.length == operation.text.utf16.count else { throw CoreImageEditError.textDoesNotFit }
        try drawing { context in context.textMatrix = .identity; CTFrameDraw(frame, context) }
        var fonts = Set<String>()
        guard let lines = CTFrameGetLines(frame) as? [CTLine] else { throw CoreImageEditError.renderingFailed }
        for line in lines {
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { throw CoreImageEditError.renderingFailed }
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let actual = attributes[kCTFontAttributeName] else { throw CoreImageEditError.renderingFailed }
                let reference = actual as CFTypeRef
                guard CFGetTypeID(reference) == CTFontGetTypeID() else { throw CoreImageEditError.renderingFailed }
                // CoreText字典的CF类型先核对，才将同一CF引用绑定为字体。
                let resolved = unsafeBitCast(reference, to: CTFont.self)
                fonts.insert(CTFontCopyPostScriptName(resolved) as String)
            }
        }
        return fonts.sorted()
    }
    private mutating func drawing(_ operation: (CGContext) throws -> Void) throws {
        let width = width, height = height
        try bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo) else { throw CoreImageEditError.renderingFailed }
            try operation(context)
        }
    }
    private static func color(_ value: ImageRGBA8) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [Double(value.red) / 255, Double(value.green) / 255,
            Double(value.blue) / 255, Double(value.alpha) / 255])!
    }
}

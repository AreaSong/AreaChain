import CoreContracts
import Foundation

public enum ImageEditValidation: Error, Equatable, Sendable {
    case invalidDimensions, invalidGeometry, outsideCanvas, invalidText, invalidArrow
}
public struct ImagePixelSize: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) throws {
        let (_, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !overflow else { throw ImageEditValidation.invalidDimensions }
        self.width = width; self.height = height
    }
}
/// 所有操作使用EXIF归一方向后、该步当前canvas的左上原点像素，不使用预览点或原文件存储方向。
public struct ImagePixelRect: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public init(x: Int, y: Int, width: Int, height: Int) throws {
        let (_, xOverflow) = x.addingReportingOverflow(width), (_, yOverflow) = y.addingReportingOverflow(height)
        guard x >= 0, y >= 0, width > 0, height > 0, !xOverflow, !yOverflow else { throw ImageEditValidation.invalidGeometry }
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    func fits(_ size: ImagePixelSize) -> Bool { x + width <= size.width && y + height <= size.height }
}
public struct ImagePixelPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) throws {
        guard x.isFinite, y.isFinite, x >= 0, y >= 0 else { throw ImageEditValidation.invalidGeometry }
        self.x = x; self.y = y
    }
    func fits(_ size: ImagePixelSize) -> Bool {
        // 不能先把整数边界转Double；Int.max会被向上舍入而误放行画布外点。
        guard let column = Int(exactly: x.rounded(.up)), let row = Int(exactly: y.rounded(.up)) else { return false }
        return column <= size.width && row <= size.height
    }
}
public struct ImageRGBA8: Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let alpha: UInt8
    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
}
public struct ImageTextOverlay: Equatable, Sendable {
    public let text: String
    public let rect: ImagePixelRect
    public let fontPostScriptName: String
    public let fontSize: Double
    public let color: ImageRGBA8
    public init(text: String, rect: ImagePixelRect, fontPostScriptName: String, fontSize: Double, color: ImageRGBA8) throws {
        guard !text.isEmpty, !fontPostScriptName.isEmpty, fontSize.isFinite, fontSize > 0 else { throw ImageEditValidation.invalidText }
        self.text = text; self.rect = rect; self.fontPostScriptName = fontPostScriptName; self.fontSize = fontSize; self.color = color
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.fontPostScriptName.utf8.elementsEqual(rhs.fontPostScriptName.utf8) &&
            lhs.rect == rhs.rect && lhs.fontSize == rhs.fontSize && lhs.color == rhs.color
    }
}
public struct ImageArrowOverlay: Equatable, Sendable {
    public let start: ImagePixelPoint
    public let end: ImagePixelPoint
    public let strokeWidth: Double
    public let headLength: Double
    public let headWidth: Double
    public let color: ImageRGBA8
    public init(start: ImagePixelPoint, end: ImagePixelPoint, strokeWidth: Double, headLength: Double, headWidth: Double, color: ImageRGBA8) throws {
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance.isFinite, distance > 0, [strokeWidth, headLength, headWidth].allSatisfy({ $0.isFinite && $0 > 0 }),
              headLength <= distance else { throw ImageEditValidation.invalidArrow }
        self.start = start; self.end = end; self.strokeWidth = strokeWidth; self.headLength = headLength; self.headWidth = headWidth; self.color = color
    }
}
public struct ImageOpaqueRedaction: Equatable, Sendable {
    public let rect: ImagePixelRect
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public init(rect: ImagePixelRect, red: UInt8, green: UInt8, blue: UInt8) {
        self.rect = rect; self.red = red; self.green = green; self.blue = blue
    }
}
public enum ImageEditOperation: Equatable, Sendable {
    case crop(ImagePixelRect)
    case rotateClockwise90
    case text(ImageTextOverlay)
    case arrow(ImageArrowOverlay)
    case redact(ImageOpaqueRedaction)
}
/// 定义只描述固定输入和顺序处理，不选择更新原对象、另存、编码格式或持久发布策略。
public struct ImageEditDefinition: Equatable, Sendable {
    public let source: ContentVersionRef
    public let originalSize: ImagePixelSize
    public let operations: [ImageEditOperation]
    public let outputSize: ImagePixelSize
    public init(source: ContentVersionRef, originalSize: ImagePixelSize, operations: [ImageEditOperation]) throws {
        var size = originalSize
        for operation in operations {
            switch operation {
            case .crop(let rect):
                guard rect.fits(size) else { throw ImageEditValidation.outsideCanvas }
                size = try .init(width: rect.width, height: rect.height)
            case .rotateClockwise90: size = try .init(width: size.height, height: size.width)
            case .text(let text): guard text.rect.fits(size) else { throw ImageEditValidation.outsideCanvas }
            case .arrow(let arrow):
                guard arrow.start.fits(size), arrow.end.fits(size) else { throw ImageEditValidation.outsideCanvas }
            case .redact(let value): guard value.rect.fits(size) else { throw ImageEditValidation.outsideCanvas }
            }
        }
        self.source = source; self.originalSize = originalSize; self.operations = operations; outputSize = size
    }
}

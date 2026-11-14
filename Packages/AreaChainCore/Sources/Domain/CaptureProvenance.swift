import CoreContracts
import Foundation

public enum CaptureMode: String, Sendable { case display, window, region }
public enum CaptureSourceKind: String, Sendable { case display, window }
public enum CaptureCoordinateSpace: String, Sendable {
    case screenPointsBottomLeft, sourcePointsTopLeft, sourcePixelsTopLeft
}
public struct CaptureSourceDescription: Equatable, Sendable {
    public let kind: CaptureSourceKind
    /// 仅捕获时可得的数值事实，不是跨进程身份、选择器或访问资格。
    public let nativeID: UInt64?
    public init(kind: CaptureSourceKind, nativeID: UInt64? = nil) { self.kind = kind; self.nativeID = nativeID }
}
public struct CaptureRect: Equatable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) throws {
        guard [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0,
              (x + width).isFinite, (y + height).isFinite else { throw ResourceValidation.invalidMetadata }
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}
/// x'=a*x+c*y+tx, y'=b*x+d*y+ty；目标为本张输出图像的左上原点像素坐标。
public struct CaptureAffineTransform: Equatable, Sendable {
    public let a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double
    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) throws {
        let determinant = a * d - b * c
        guard [a, b, c, d, tx, ty, determinant].allSatisfy(\.isFinite), determinant != 0 else { throw ResourceValidation.invalidMetadata }
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    func mapsFinite(_ rect: CaptureRect) -> Bool {
        for x in [rect.x, rect.x + rect.width] {
            for y in [rect.y, rect.y + rect.height] {
                guard (a * x + c * y + tx).isFinite, (b * x + d * y + ty).isFinite else { return false }
            }
        }
        return true
    }
}
public struct CapturePiece: Equatable, Sendable {
    public let source: CaptureSourceDescription
    public let coordinateSpace: CaptureCoordinateSpace
    public let sourceRect: CaptureRect
    public let sourceToOutput: CaptureAffineTransform
    /// 同一输出像素坐标中的实际覆盖区域；不规定多piece的拼接/缩放/排除策略。
    public let outputRect: CaptureRect
    public let sourceScaleX: Double?
    public let sourceScaleY: Double?
    public init(source: CaptureSourceDescription, coordinateSpace: CaptureCoordinateSpace, sourceRect: CaptureRect,
                sourceToOutput: CaptureAffineTransform, outputRect: CaptureRect, sourceScaleX: Double? = nil, sourceScaleY: Double? = nil) {
        self.source = source; self.coordinateSpace = coordinateSpace; self.sourceRect = sourceRect
        self.sourceToOutput = sourceToOutput; self.outputRect = outputRect
        self.sourceScaleX = sourceScaleX; self.sourceScaleY = sourceScaleY
    }
}
public struct CaptureProvenance: Equatable, Sendable {
    public let mode: CaptureMode
    public let capturedAt: Instant
    public let pixelWidth: Int, pixelHeight: Int
    public let pieces: [CapturePiece]
    public let outputPixelsPerPoint: Double?
    public init(mode: CaptureMode, capturedAt: Instant, pixelWidth: Int, pixelHeight: Int, pieces: [CapturePiece],
                outputPixelsPerPoint: Double? = nil) throws {
        guard pixelWidth > 0, pixelHeight > 0, !pieces.isEmpty, pieces.allSatisfy({
            $0.outputRect.x >= 0 && $0.outputRect.y >= 0 && $0.outputRect.x + $0.outputRect.width <= Double(pixelWidth) &&
                $0.outputRect.y + $0.outputRect.height <= Double(pixelHeight) &&
                $0.sourceToOutput.mapsFinite($0.sourceRect) &&
                ($0.sourceScaleX.map { $0.isFinite && $0 > 0 } ?? true) &&
                ($0.sourceScaleY.map { $0.isFinite && $0 > 0 } ?? true)
        }), outputPixelsPerPoint.map({ $0.isFinite && $0 > 0 }) ?? true else { throw ResourceValidation.invalidMetadata }
        self.mode = mode; self.capturedAt = capturedAt; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.pieces = pieces
        self.outputPixelsPerPoint = outputPixelsPerPoint
    }
}

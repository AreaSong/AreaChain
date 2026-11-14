import CoreGraphics
import Foundation
import Domain

struct CoreCapturePixelPiece: Sendable {
    let nativeID: UInt32
    let isWindow: Bool
    let coordinateSpace: CaptureCoordinateSpace
    let sourceRect: CGRect
    let outputRect: CGRect
    let transform: CGAffineTransform
    let sourceScaleX: Double
    let sourceScaleY: Double
}
struct CoreCapturePixels: @unchecked Sendable {
    let id: UUID
    let image: CGImage
    let capturedAt: Date
    let outputPixelsPerPoint: Double
    let pieces: [CoreCapturePixelPiece]
}

struct CoreCapturedBatch: @unchecked Sendable {
    let request: CoreCaptureRequest
    let frames: [CoreCapturePixels]
}

protocol CoreCaptureProvider: Sendable {
    func capture(_ request: CoreCaptureRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CoreCapturedBatch
}

final class CoreCaptureCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func check() throws {
        if isCancelled || Task.isCancelled { throw CoreCaptureError.cancelled }
    }
}

/// 只消费调用方生成的像素及目录，不枚举系统来源或调用任何屏幕权限/捕获API。
actor CoreSyntheticCaptureProvider: CoreCaptureProvider {
    private var displays: [UInt32: CoreCaptureSurface]
    private var windows: [UInt32: CoreCaptureWindow]
    private let makePixels: @Sendable (CoreCaptureRequest) throws -> [CoreCapturePixels]
    private(set) var captureCount = 0
    init(displays: [CoreCaptureSurface], windows: [CoreCaptureWindow],
         makePixels: @escaping @Sendable (CoreCaptureRequest) throws -> [CoreCapturePixels]) {
        self.displays = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0) })
        self.windows = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }); self.makePixels = makePixels
    }
    func removeDisplay(_ id: UInt32) { displays.removeValue(forKey: id) }
    func removeWindow(_ id: UInt32) { windows.removeValue(forKey: id) }
    func replaceDisplay(_ value: CoreCaptureSurface) { displays[value.id] = value }
    func capture(_ request: CoreCaptureRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CoreCapturedBatch {
        try cancellation.check(); try validate(request.target)
        captureCount += 1
        let frames = try makePixels(request)
        for frame in frames { try limits.validate(width: frame.image.width, height: frame.image.height) }
        try cancellation.check()
        return .init(request: request, frames: frames)
    }
    private func validate(_ target: CoreCaptureTarget) throws {
        switch target {
        case .display(let expected): try validateDisplay(expected)
        case .window(let expected):
            guard let actual = windows[expected.id] else { throw CoreCaptureError.targetUnavailable }
            guard actual == expected else { throw CoreCaptureError.targetChanged }
        case .region(let rect, let surfaces):
            guard rect.width.isFinite, rect.height.isFinite, rect.minX.isFinite, rect.minY.isFinite,
                  rect.width > 0, rect.height > 0, !surfaces.isEmpty else { throw CoreCaptureError.invalidTarget }
            for surface in surfaces { try validateDisplay(surface) }
        }
    }
    private func validateDisplay(_ expected: CoreCaptureSurface) throws {
        guard let actual = displays[expected.id] else { throw CoreCaptureError.targetUnavailable }
        guard actual == expected else { throw CoreCaptureError.targetChanged }
    }
}

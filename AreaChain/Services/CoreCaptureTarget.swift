import CoreGraphics
import Foundation

/// 运行时目标只描述一次选择；nativeID、名称和坐标均不构成系统访问授权。
enum CoreCaptureMode: String, Equatable, Sendable { case display, window, region }
enum CoreCaptureOrigin: String, Equatable, Sendable { case synthetic, platform }
struct CoreCaptureSelection: Equatable, Sendable {
    let target: CoreCaptureTarget
    let origin: CoreCaptureOrigin
    var directoryGeneration: UUID?
}

enum CoreCaptureRegionOutput: Equatable, Sendable { case singleCanvas }

struct CoreCaptureSurface: Equatable, Sendable {
    let id: UInt32
    let bounds: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    let generation: UUID
}

struct CoreCaptureWindow: Equatable, Sendable {
    let id: UInt32
    let processID: Int32
    /// 平台身份几何；不据此反算capturable content的原scale或输出尺寸。
    let bounds: CGRect
    let generation: UUID
}

enum CoreCaptureTarget: Equatable, Sendable {
    case display(CoreCaptureSurface)
    case window(CoreCaptureWindow)
    /// 区域统一为全局左上原点屏幕点，禁止直接拿SwiftUI局部点当像素。
    case region(bounds: CGRect, surfaces: [CoreCaptureSurface])
    var mode: CoreCaptureMode {
        switch self {
        case .display: .display
        case .window: .window
        case .region: .region
        }
    }
}

struct CoreCapturePolicy: Equatable, Sendable {
    let controlWindowIDs: [UInt32]
    let regionOutput: CoreCaptureRegionOutput = .singleCanvas
    init(controlWindowIDs: [UInt32] = []) { self.controlWindowIDs = controlWindowIDs }
    func exclusions(for target: CoreCaptureTarget) -> [UInt32] {
        if case .window(let window) = target { return controlWindowIDs.filter { $0 != window.id } }
        return controlWindowIDs
    }
}

struct CoreCaptureRequest: Equatable, Sendable {
    let id: UUID
    let target: CoreCaptureTarget
    let policy: CoreCapturePolicy
    let origin: CoreCaptureOrigin
    init(id: UUID, target: CoreCaptureTarget, policy: CoreCapturePolicy, origin: CoreCaptureOrigin = .synthetic) {
        self.id = id; self.target = target; self.policy = policy; self.origin = origin
    }
}

struct CoreCaptureLimits: Equatable, Sendable {
    let maximumPixels: Int
    let maximumDimension: Int
    func validate(width: Int, height: Int) throws {
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, width > 0, height > 0, maximumPixels > 0, maximumDimension > 0,
              width <= maximumDimension, height <= maximumDimension, pixels <= maximumPixels else { throw CoreCaptureError.budget }
    }
}

enum CoreCaptureError: Error, Equatable, Sendable {
    case busy, cancelled, invalidTarget, targetUnavailable, targetChanged, unresolvedPolicy, budget
    case invalidResult, unavailable, permissionRequired, controlHostNotReady, unpreparedPublication, uncertainPublication
}

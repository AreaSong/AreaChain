import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// 三模式共享一次选择；所有源及输出在局部完成后才返回，失败不会产生可发布batch。
@MainActor final class CoreSCKPlatformCaptureProvider: CoreCaptureProvider {
    private let directory: CoreSCKCaptureDirectory
    private let snapshot: CoreSCKCaptureDirectorySnapshot
    init(directory: CoreSCKCaptureDirectory, snapshot: CoreSCKCaptureDirectorySnapshot) {
        self.directory = directory; self.snapshot = snapshot
    }

    func capture(_ request: CoreCaptureRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CoreCapturedBatch {
        try cancellation.check()
        let planned = try directory.frameRequests(snapshot: snapshot, target: request.target, policy: request.policy)
        try validateBudget(target: request.target, requests: planned, limits: limits)
        try await directory.revalidate(snapshot: snapshot, target: request.target, policy: request.policy)
        try cancellation.check()
        var clipped: [CoreCaptureClippedSurfaceImage] = []
        var windowImage: CGImage?
        for item in planned {
            try cancellation.check()
            let image = try await directory.capture(item, snapshot: snapshot, limits: limits, cancellation: cancellation)
            try cancellation.check()
            switch item {
            case .display(let fact, let bounds, _):
                clipped.append(.init(surface: fact.surface(generation: snapshot.generation), captureBounds: bounds, image: image))
            case .window:
                windowImage = image
            }
        }
        try await directory.revalidate(snapshot: snapshot, target: request.target, policy: request.policy)
        try cancellation.check()
        let pixels: CoreCapturePixels
        switch request.target {
        case .display(let surface):
            pixels = try CoreCaptureCompositor().compose(region: surface.bounds, clippedSources: clipped, limits: limits)
        case .region(let bounds, _):
            pixels = try CoreCaptureCompositor().compose(region: bounds, clippedSources: clipped, limits: limits)
        case .window(let window):
            guard let image = windowImage, let first = planned.first, case .window(let fact) = first,
                  image.width == fact.pixelWidth, image.height == fact.pixelHeight else { throw CoreCaptureError.invalidResult }
            pixels = try CoreCaptureCompositor().compose(windowContent: .init(window: window,
                contentRect: fact.captureContentRect, nativeScale: fact.nativeScale, image: image), limits: limits)
        }
        try cancellation.check()
        return .init(request: request, frames: [pixels])
    }

    private func validateBudget(target: CoreCaptureTarget, requests: [CoreSCKFrameRequest], limits: CoreCaptureLimits) throws {
        if let first = requests.first, case .window(let fact) = first {
            try limits.validate(width: fact.pixelWidth, height: fact.pixelHeight)
            return
        }
        let bounds: CGRect
        switch target {
        case .display(let surface): bounds = surface.bounds
        case .region(let region, _): bounds = region
        case .window: throw CoreCaptureError.invalidTarget
        }
        let scale = requests.reduce(0.0) { current, request in
            guard case .display(let fact, _, _) = request else { return current }
            return max(current, max(Double(fact.pixelWidth) / fact.bounds.width, Double(fact.pixelHeight) / fact.bounds.height))
        }
        guard let width = Int(exactly: ceil(bounds.width * scale)), let height = Int(exactly: ceil(bounds.height * scale)) else {
            throw CoreCaptureError.budget
        }
        try limits.validate(width: width, height: height)
    }
}

/// 系统对象仅在此MainActor适配器持有；初始化不调用目录、许可请求或截图。
@MainActor final class CoreSCKSystemCaptureBackend: CoreSCKCaptureBackend {
    private var displays: [UInt32: (fact: CoreSCKDisplayFact, source: SCDisplay)] = [:]
    private var windows: [UInt32: (fact: CoreSCKWindowFact, source: SCWindow)] = [:]
    func validateRuntime() throws {
        #if AREACHAIN_QA && AREACHAIN_INTERACTIVE_QA
        let info = Bundle.main.infoDictionary ?? [:]
        guard let identifier = Bundle.main.bundleIdentifier,
              identifier.hasPrefix("com.areachain.privacy-qa."), identifier.hasSuffix(".interactive"),
              info["AreaChainBuildRole"] as? String == "qa",
              info["AreaChainQABundleIdentifier"] as? String == identifier,
              info["AreaChainQAExecutionMode"] as? String == "interactive" else { throw CoreCaptureError.unavailable }
        #else
        throw CoreCaptureError.unavailable
        #endif
    }
    func permissionGranted() -> Bool {
        do { try validateRuntime() } catch { return false }
        return CGPreflightScreenCaptureAccess()
    }

    func readSources() async throws -> CoreSCKDirectoryFacts {
        try validateRuntime()
        guard permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        displays = [:]; windows = [:]
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { throw CoreSCKCaptureDiagnostic(stage: .targetLookup, reason: .platformFailure, failure: .unavailable, underlying: error) }
        guard permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        for display in content.displays {
            guard displays[display.displayID] == nil else { throw CoreSCKCaptureDirectoryFailure.invalidDirectory }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let size = try Self.pixelSize(points: filter.contentRect.size, scale: Double(filter.pointPixelScale))
            let fact = CoreSCKDisplayFact(id: display.displayID, bounds: display.frame, pixelWidth: size.width, pixelHeight: size.height)
            displays[display.displayID] = (fact, display)
        }
        for window in content.windows {
            // 无拥有进程的系统表面不作为可选择的应用窗口，不以猜测PID补全。
            guard let application = window.owningApplication else { continue }
            guard windows[window.windowID] == nil else { throw CoreSCKCaptureDirectoryFailure.invalidDirectory }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = try Self.pixelSize(points: filter.contentRect.size, scale: Double(filter.pointPixelScale))
            let fact = CoreSCKWindowFact(id: window.windowID, processID: application.processID, identityFrame: window.frame,
                captureContentRect: filter.contentRect, nativeScale: Double(filter.pointPixelScale), pixelWidth: size.width, pixelHeight: size.height)
            windows[window.windowID] = (fact, window)
        }
        return .init(displays: displays.values.map(\.fact), windows: windows.values.map(\.fact))
    }

    func capture(_ request: CoreSCKFrameRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CGImage {
        try validateRuntime(); try cancellation.check()
        guard permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        let prepared = try setup(request, limits: limits)
        try cancellation.check()
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: prepared.filter, configuration: prepared.configuration) }
        catch { throw CoreSCKCaptureDiagnostic(stage: .capture, reason: .platformFailure, failure: .unavailable, underlying: error) }
        try validateRuntime(); try cancellation.check()
        guard permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        guard image.width == prepared.configuration.width, image.height == prepared.configuration.height else {
            throw CoreCaptureError.invalidResult
        }
        return image
    }

    private func setup(_ request: CoreSCKFrameRequest, limits: CoreCaptureLimits) throws -> (filter: SCContentFilter, configuration: SCStreamConfiguration) {
        let filter: SCContentFilter
        let configuration = try Self.configuration(for: request, limits: limits)
        switch request {
        case .window(let expected):
            guard let entry = windows[expected.id] else { throw CoreCaptureError.targetUnavailable }
            guard entry.fact == expected, entry.source.frame == expected.identityFrame,
                  entry.source.owningApplication?.processID == expected.processID else { throw CoreCaptureError.targetChanged }
            filter = SCContentFilter(desktopIndependentWindow: entry.source)
            let size = try Self.pixelSize(points: filter.contentRect.size, scale: Double(filter.pointPixelScale))
            guard filter.contentRect == expected.captureContentRect, Double(filter.pointPixelScale) == expected.nativeScale,
                  size.width == expected.pixelWidth, size.height == expected.pixelHeight else { throw CoreCaptureError.targetChanged }
        case .display(let expected, let bounds, let exclusions):
            guard let entry = displays[expected.id] else { throw CoreCaptureError.targetUnavailable }
            guard entry.fact == expected, entry.source.frame == expected.bounds else { throw CoreCaptureError.targetChanged }
            guard expected.bounds.contains(bounds), !bounds.isEmpty else { throw CoreCaptureError.invalidTarget }
            let controls = try exclusions.map { id -> SCWindow in
                guard let control = windows[id], control.fact.processID == ProcessInfo.processInfo.processIdentifier else {
                    throw CoreCaptureError.invalidTarget
                }
                return control.source
            }
            filter = SCContentFilter(display: entry.source, excludingWindows: controls)
            let fullSize = try Self.pixelSize(points: filter.contentRect.size, scale: Double(filter.pointPixelScale))
            guard fullSize.width == expected.pixelWidth, fullSize.height == expected.pixelHeight else { throw CoreCaptureError.targetChanged }
        }
        return (filter, configuration)
    }

    /// 纯构造可验证取整和aspect契约，不枚举来源或调用截图。
    static func configuration(for request: CoreSCKFrameRequest, limits: CoreCaptureLimits) throws -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        switch request {
        case .window(let fact):
            guard fact.hasConsistentGeometry else { throw CoreSCKCaptureDirectoryFailure.invalidDirectory }
            configuration.width = fact.pixelWidth; configuration.height = fact.pixelHeight
            configuration.ignoreShadowsSingleWindow = true; configuration.includeChildWindows = false
        case .display(let fact, let bounds, _):
            guard fact.bounds.contains(bounds), !bounds.isEmpty, let local = request.localSourceRect else { throw CoreCaptureError.invalidTarget }
            // 全局左上屏幕点转display局部logical points；不将像素scale重复应用至sourceRect。
            configuration.sourceRect = local
            let x = Double(fact.pixelWidth) / fact.bounds.width, y = Double(fact.pixelHeight) / fact.bounds.height
            let size = try Self.pixelSize(points: .init(width: bounds.width * x, height: bounds.height * y), scale: 1)
            configuration.width = size.width; configuration.height = size.height
        }
        try limits.validate(width: configuration.width, height: configuration.height)
        // ceil尺寸的整个栅格代表captureBounds；禁止系统为保持比例悄悄加入空边。
        configuration.preservesAspectRatio = false
        configuration.showsCursor = false; configuration.capturesAudio = false
        return configuration
    }

    private static func pixelSize(points: CGSize, scale: Double) throws -> (width: Int, height: Int) {
        let width = ceil(points.width * scale), height = ceil(points.height * scale)
        guard scale.isFinite, scale > 0, width.isFinite, height.isFinite,
              let wide = Int(exactly: width), let high = Int(exactly: height), wide > 0, high > 0 else {
            throw CoreCaptureError.invalidResult
        }
        return (wide, high)
    }
}

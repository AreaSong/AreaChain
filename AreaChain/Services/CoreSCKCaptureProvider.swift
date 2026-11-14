import AppKit
import Domain
import Foundation
@preconcurrency import ScreenCaptureKit

/// 诊断仅保留稳定原因、系统码及已匹配自有目标的有限矩形，不携带目录、标题或平台对象。
struct CoreSCKCaptureDiagnostic: Error, Equatable, Sendable {
    enum Stage: String, Sendable { case registration, targetLookup, filterSetup, capture, postvalidation }
    enum Reason: String, Sendable {
        case buildUnavailable, identifierFormatMismatch, bundleIdentifierMismatch, declaredIdentifierMismatch
        case buildRoleMismatch, executionModeMismatch, invalidWindowNumber, windowNotVisible
        case registrationHalted, windowReleased, windowIdentityChanged, appKitFrameChanged
        case frozenTargetMismatch, windowNotFound, ambiguousWindow, windowNotOnScreen
        case platformFrameChanged, generationChanged, invalidPlatformFrame, unsupportedTarget
        case invalidScale, invalidOutputExtent, dimensionBudget, pixelBudget, outputSizeMismatch
        case cancelled, platformFailure
    }
    struct Rect: Equatable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        init?(_ value: CGRect) {
            let values = [value.origin.x, value.origin.y, value.width, value.height]
            guard values.allSatisfy(\.isFinite) else { return nil }
            x = value.origin.x; y = value.origin.y; width = value.width; height = value.height
        }
    }
    struct FrameChange: Equatable, Sendable {
        let expected: Rect
        let actual: Rect

        init?(expected: CGRect, actual: CGRect) {
            guard let expected = Rect(expected), let actual = Rect(actual) else { return nil }
            self.expected = expected; self.actual = actual
        }
    }
    let stage: Stage
    let reason: Reason
    let failure: CoreCaptureError
    let underlyingDomain: String?
    let underlyingCode: Int?
    let expectedFrame: Rect?
    let actualFrame: Rect?

    init(stage: Stage, reason: Reason, failure: CoreCaptureError, underlying: Error? = nil, frameChange: FrameChange? = nil) {
        self.stage = stage; self.reason = reason; self.failure = failure
        let frames = reason == .platformFrameChanged ? frameChange : nil
        expectedFrame = frames?.expected; actualFrame = frames?.actual
        let systemDomains = [SCStreamErrorDomain, NSOSStatusErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain]
        if let error = underlying as NSError?, systemDomains.contains(error.domain) {
            underlyingDomain = error.domain; underlyingCode = error.code
        } else {
            underlyingDomain = nil; underlyingCode = nil
        }
    }
}

/// 登记只限制本候选的输入，不构成系统屏幕录制授权。调用方必须持有自建合成窗口。
@MainActor final class CoreSCKCaptureRegistration {
    private weak var window: NSWindow?
    private let bundleIdentifier: String
    private let windowID: UInt32
    private let generation = UUID()
    private let processID = ProcessInfo.processInfo.processIdentifier
    private var appKitFrame: CGRect?
    private var frozenTarget: CoreCaptureWindow?
    private var halted = false

    init(window: NSWindow, expectedBundleIdentifier: String) throws {
        #if AREACHAIN_QA && AREACHAIN_INTERACTIVE_QA
        let info = Bundle.main.infoDictionary ?? [:]
        guard expectedBundleIdentifier.hasPrefix("com.areachain.privacy-qa."),
              expectedBundleIdentifier.hasSuffix(".interactive") else {
            throw Self.failure(.registration, .identifierFormatMismatch, .unavailable)
        }
        guard Bundle.main.bundleIdentifier == expectedBundleIdentifier else {
            throw Self.failure(.registration, .bundleIdentifierMismatch, .unavailable)
        }
        guard info["AreaChainQABundleIdentifier"] as? String == expectedBundleIdentifier else {
            throw Self.failure(.registration, .declaredIdentifierMismatch, .unavailable)
        }
        guard info["AreaChainBuildRole"] as? String == "qa" else {
            throw Self.failure(.registration, .buildRoleMismatch, .unavailable)
        }
        guard info["AreaChainQAExecutionMode"] as? String == "interactive" else {
            throw Self.failure(.registration, .executionModeMismatch, .unavailable)
        }
        guard window.windowNumber > 0, let identifier = UInt32(exactly: window.windowNumber) else {
            throw Self.failure(.registration, .invalidWindowNumber, .unavailable)
        }
        guard window.isVisible else { throw Self.failure(.registration, .windowNotVisible, .unavailable) }
        self.window = window; windowID = identifier; bundleIdentifier = expectedBundleIdentifier
        #else
        throw Self.failure(.registration, .buildUnavailable, .unavailable)
        #endif
    }

    /// 首次调用才取得当前进程目录；已冻结目标不会因窗口移动或重用ID而重新选择。
    func target() async throws -> CoreCaptureWindow {
        try validateLocal(stage: .targetLookup)
        let before = try localFrame()
        let candidate = try await platformWindow(stage: .targetLookup)
        guard before == (try localFrame()) else { throw Self.failure(.targetLookup, .appKitFrameChanged, .targetChanged) }
        if let frozenTarget {
            try validate(candidate, against: frozenTarget, stage: .targetLookup)
            return frozenTarget
        }
        let value = CoreCaptureWindow(id: windowID, processID: processID, bounds: candidate.frame, generation: generation)
        guard Self.valid(candidate.frame) else { throw Self.failure(.targetLookup, .invalidPlatformFrame, .invalidTarget) }
        appKitFrame = before; frozenTarget = value
        return value
    }

    fileprivate func matchedWindow(_ expected: CoreCaptureWindow,
                                   stage: CoreSCKCaptureDiagnostic.Stage) async throws -> SCWindow {
        try validateLocal(stage: stage)
        guard let frozenTarget, frozenTarget == expected else { throw Self.failure(stage, .frozenTargetMismatch, .targetChanged) }
        let candidate = try await platformWindow(stage: stage)
        try validateLocal(stage: stage); try validate(candidate, against: expected, stage: stage)
        return candidate
    }

    fileprivate func stopAfterPlatformFailure() { halted = true }

    private func platformWindow(stage: CoreSCKCaptureDiagnostic.Stage) async throws -> SCWindow {
        // currentProcess不是单窗ACL，返回项仍须按登记身份逐项筛选；禁止全局枚举回退。
        let content: SCShareableContent
        do { content = try await SCShareableContent.currentProcess }
        catch { halted = true; throw CoreSCKCaptureDiagnostic(stage: stage, reason: .platformFailure, failure: .unavailable, underlying: error) }
        let matches = content.windows.filter {
            $0.windowID == windowID && $0.owningApplication?.processID == processID &&
                $0.owningApplication?.bundleIdentifier == bundleIdentifier
        }
        guard !matches.isEmpty else {
            let hasSameID = content.windows.contains { $0.windowID == windowID }
            throw Self.failure(stage, hasSameID ? .windowIdentityChanged : .windowNotFound, .targetUnavailable)
        }
        guard matches.count == 1, let candidate = matches.first else { throw Self.failure(stage, .ambiguousWindow, .targetUnavailable) }
        guard candidate.isOnScreen else { throw Self.failure(stage, .windowNotOnScreen, .targetUnavailable) }
        return candidate
    }

    private func validateLocal(stage: CoreSCKCaptureDiagnostic.Stage) throws {
        guard !halted else { throw Self.failure(stage, .registrationHalted, .targetUnavailable) }
        guard Bundle.main.bundleIdentifier == bundleIdentifier else { throw Self.failure(stage, .bundleIdentifierMismatch, .targetUnavailable) }
        guard let window else { throw Self.failure(stage, .windowReleased, .targetUnavailable) }
        guard window.windowNumber == Int(windowID) else { throw Self.failure(stage, .windowIdentityChanged, .targetUnavailable) }
        guard window.isVisible else { throw Self.failure(stage, .windowNotVisible, .targetUnavailable) }
        if let appKitFrame, appKitFrame != window.frame { throw Self.failure(stage, .appKitFrameChanged, .targetChanged) }
    }

    private func localFrame() throws -> CGRect {
        try validateLocal(stage: .targetLookup)
        guard let window else { throw Self.failure(.targetLookup, .windowReleased, .targetUnavailable) }
        return window.frame
    }

    private func validate(_ candidate: SCWindow, against expected: CoreCaptureWindow, stage: CoreSCKCaptureDiagnostic.Stage) throws {
        guard candidate.windowID == expected.id, candidate.owningApplication?.processID == expected.processID else {
            throw Self.failure(stage, .windowIdentityChanged, .targetChanged)
        }
        let actualFrame = candidate.frame
        guard actualFrame == expected.bounds else {
            throw CoreSCKCaptureDiagnostic(stage: stage, reason: .platformFrameChanged, failure: .targetChanged,
                frameChange: .init(expected: expected.bounds, actual: actualFrame))
        }
        guard expected.generation == generation else { throw Self.failure(stage, .generationChanged, .targetChanged) }
    }

    private static func failure(_ stage: CoreSCKCaptureDiagnostic.Stage, _ reason: CoreSCKCaptureDiagnostic.Reason,
                                _ failure: CoreCaptureError) -> CoreSCKCaptureDiagnostic {
        .init(stage: stage, reason: reason, failure: failure)
    }

    private static func valid(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
}

/// 仅登记自有QA窗口的候选；显示器/区域仍由独立平台接入与验收交付，不能退回此单窗路径。
@MainActor final class CoreSCKCaptureProvider: CoreCaptureProvider {
    private let registration: CoreSCKCaptureRegistration
    init(registration: CoreSCKCaptureRegistration) { self.registration = registration }

    func capture(_ request: CoreCaptureRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CoreCapturedBatch {
        try checkCancellation(cancellation, stage: .capture)
        guard case .window(let expected) = request.target else {
            throw CoreSCKCaptureDiagnostic(stage: .capture, reason: .unsupportedTarget, failure: .unavailable)
        }
        let window = try await registration.matchedWindow(expected, stage: .targetLookup)
        try checkCancellation(cancellation, stage: .capture)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = try configuration(filter: filter, limits: limits)
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
        catch {
            registration.stopAfterPlatformFailure()
            throw CoreSCKCaptureDiagnostic(stage: .capture, reason: .platformFailure, failure: .unavailable, underlying: error)
        }
        let completedAt = Date()
        try checkCancellation(cancellation, stage: .postvalidation)
        _ = try await registration.matchedWindow(expected, stage: .postvalidation)
        try checkCancellation(cancellation, stage: .postvalidation)
        guard image.width == configuration.width, image.height == configuration.height else {
            throw CoreSCKCaptureDiagnostic(stage: .postvalidation, reason: .outputSizeMismatch, failure: .invalidResult)
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let piece = CoreCapturePixelPiece(nativeID: expected.id, isWindow: true, coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: rect, outputRect: rect, transform: .identity,
            sourceScaleX: Double(filter.pointPixelScale), sourceScaleY: Double(filter.pointPixelScale))
        let pixels = CoreCapturePixels(id: UUID(), image: image, capturedAt: completedAt,
            outputPixelsPerPoint: Double(filter.pointPixelScale), pieces: [piece])
        return .init(request: request, frames: [pixels])
    }

    private func configuration(filter: SCContentFilter, limits: CoreCaptureLimits) throws -> SCStreamConfiguration {
        let scale = Double(filter.pointPixelScale)
        let width = ceil(filter.contentRect.width * scale), height = ceil(filter.contentRect.height * scale)
        guard scale.isFinite, scale > 0 else { throw filterFailure(.invalidScale) }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw filterFailure(.invalidOutputExtent) }
        guard width <= Double(limits.maximumDimension), height <= Double(limits.maximumDimension) else {
            throw filterFailure(.dimensionBudget)
        }
        guard let pixelsWide = Int(exactly: width), let pixelsHigh = Int(exactly: height) else {
            throw filterFailure(.invalidOutputExtent)
        }
        do { try limits.validate(width: pixelsWide, height: pixelsHigh) }
        catch { throw filterFailure(.pixelBudget) }
        let configuration = SCStreamConfiguration()
        configuration.width = pixelsWide; configuration.height = pixelsHigh
        configuration.showsCursor = false; configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.includeChildWindows = false
        return configuration
    }

    private func filterFailure(_ reason: CoreSCKCaptureDiagnostic.Reason) -> CoreSCKCaptureDiagnostic {
        .init(stage: .filterSetup, reason: reason, failure: .budget)
    }

    private func checkCancellation(_ cancellation: CoreCaptureCancellation, stage: CoreSCKCaptureDiagnostic.Stage) throws {
        do { try cancellation.check() }
        catch { throw CoreSCKCaptureDiagnostic(stage: stage, reason: .cancelled, failure: .cancelled) }
    }

}

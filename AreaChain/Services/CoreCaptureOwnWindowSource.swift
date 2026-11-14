import AppKit

struct CoreCaptureCleanup: Equatable, Sendable {
    let candidateClosed: Bool
    let finishCount: Int
}
struct CoreCaptureOwnWindowFailure: Error, Sendable {
    let diagnostic: CoreSCKCaptureDiagnostic?
    let failure: CoreCaptureError
    let cleanup: CoreCaptureCleanup
}

@MainActor struct CoreCaptureLaunch {
    let target: CoreCaptureTarget
    let provider: any CoreCaptureProvider
    let finish: () -> CoreCaptureCleanup?
}

/// 只有显式命令才调用此工厂；初始化和合成目录刷新均不进入平台API。
@MainActor enum CoreCaptureOwnWindowSource {
    static func prepare(_ cancellation: CoreCaptureCancellation) async throws -> CoreCaptureLaunch {
        #if AREACHAIN_QA && AREACHAIN_INTERACTIVE_QA
        try cancellation.check()
        guard let identifier = Bundle.main.bundleIdentifier else {
            throw CoreSCKCaptureDiagnostic(stage: .registration, reason: .bundleIdentifierMismatch, failure: .unavailable)
        }
        let owner = CoreCaptureQATargetWindow(registry: WindowRegistry())
        let window = try owner.construct()
        window.setFrameOrigin(NSPoint(x: 40, y: 40)); window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded(); window.display()
        do {
            let registration = try CoreSCKCaptureRegistration(window: window, expectedBundleIdentifier: identifier)
            let target = try await registration.target()
            try cancellation.check()
            return .init(target: .window(target), provider: CoreSCKCaptureProvider(registration: registration), finish: {
                window.orderOut(nil); window.close(); owner.detachHostedWindow()
                return .init(candidateClosed: !window.isVisible, finishCount: 1)
            })
        } catch {
            window.orderOut(nil); window.close(); owner.detachHostedWindow()
            throw CoreCaptureOwnWindowFailure(diagnostic: error as? CoreSCKCaptureDiagnostic,
                failure: (error as? CoreSCKCaptureDiagnostic)?.failure ?? (error as? CoreCaptureError) ?? .unavailable,
                cleanup: .init(candidateClosed: !window.isVisible, finishCount: 1))
        }
        #else
        throw CoreCaptureError.unavailable
        #endif
    }
}

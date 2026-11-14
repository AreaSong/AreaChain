import CoreGraphics
import CoreContracts
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureSessionTests {
    @Test(arguments: [CoreCaptureMode.display, .window, .region])
    func syntheticModesCaptureOnceAndKeepTheFrozenTarget(mode: CoreCaptureMode) async throws {
        let world = CaptureSyntheticWorld()
        let provider = world.provider()
        let session = CoreCaptureSession(provider: provider, limits: world.limits)
        let target = world.target(mode)
        try session.capture(target: target, policy: world.policy)
        await session.work?.value
        let result = try #require(session.current)
        let count = await provider.captureCount
        #expect(count == 1 && result.request.target == target && result.request.policy == world.policy)
        #expect(result.frames.count == 1 && session.state == .captured && session.published.isEmpty)
        let width = mode == .region ? 20 : 64, height = mode == .region ? 20 : 48
        #expect(result.frames[0].image.width == width && result.frames[0].image.height == height)
        let rect: CGRect
        switch target {
        case .display(let value): rect = value.bounds
        case .window(let value): rect = value.bounds
        case .region(let bounds, _): rect = bounds
        }
        let origin = rect.origin.applying(result.frames[0].pieces[0].transform)
        let corner = CGPoint(x: rect.maxX, y: rect.maxY).applying(result.frames[0].pieces[0].transform)
        #expect(origin == .zero && corner == CGPoint(x: width, y: height))
    }

    @Test func vanishedOrChangedTargetsNeverFallBackToAnotherAvailableSource() async throws {
        let world = CaptureSyntheticWorld(), provider = world.provider()
        await provider.removeDisplay(world.display.id)
        let session = CoreCaptureSession(provider: provider, limits: world.limits)
        try session.capture(target: .display(world.display), policy: world.policy); await session.work?.value
        let count = await provider.captureCount
        #expect(session.current == nil && session.captures.isEmpty && count == 0)
        #expect(session.state == .failed(.targetUnavailable))
        var changed = world.display
        changed = .init(id: changed.id, bounds: changed.bounds, pixelWidth: changed.pixelWidth,
            pixelHeight: changed.pixelHeight, generation: UUID())
        await provider.replaceDisplay(changed)
        try session.capture(target: .display(world.display), policy: world.policy); await session.work?.value
        #expect(session.current == nil && session.state == .failed(.targetChanged))
    }

    @Test func cancellationDiscardsAnIgnoringProvidersLatePixelsAndDoesNotPreparePublication() async throws {
        let world = CaptureSyntheticWorld(), barrier = CoreSearchBarrier()
        let provider = DelayedCaptureProvider(barrier: barrier)
        let session = CoreCaptureSession(provider: provider, limits: world.limits)
        try session.capture(target: .window(world.window), policy: world.policy)
        try await barrier.wait()
        session.cancel(); barrier.release(); await session.work?.value
        let count = await provider.captureCount
        #expect(count == 1 && session.state == .cancelled && session.captures.isEmpty && session.published.isEmpty)
    }

    @Test func unknownPublicationReusesFrozenOperationsAndBytesWithoutCallingCaptureAgain() async throws {
        let world = CaptureSyntheticWorld(), provider = world.provider()
        let session = CoreCaptureSession(provider: provider, limits: world.limits)
        try session.capture(target: .display(world.display), policy: world.policy); await session.work?.value
        let captured = try #require(session.current)
        let object = ObjectRef(library: .fresh(), object: .fresh())
        let request = CommitRequestRef(library: object.library, invocation: .fresh(), request: .fresh())
        let operation = CoreResourceSaveOperation(object: object, request: request)
        var submitCount = 0, retryCount = 0
        try session.installPublication(for: captured.request.id, operations: [operation], submit: {
            submitCount += 1; throw CoreCaptureError.uncertainPublication
        }, resolveAndRetry: {
            retryCount += 1; return [object]
        })
        try session.publish(captured.request.id); await session.work?.value
        #expect(session.state == .publicationUnknown && session.captures[captured.request.id]?.frames[0].id == captured.frames[0].id)
        try session.publish(captured.request.id, retry: true); await session.work?.value
        let captures = await provider.captureCount
        #expect(captures == 1 && submitCount == 1 && retryCount == 1)
        #expect(session.published[captured.request.id] == [object] && session.state == .published)
    }

    @Test func defaultsComposeOneCanvasAndExcludeOnlyControlsExceptTheExplicitTarget() throws {
        let world = CaptureSyntheticWorld()
        let policy = CoreCapturePolicy(controlWindowIDs: [world.window.id, 99])
        #expect(policy.regionOutput == .singleCanvas)
        #expect(policy.exclusions(for: .display(world.display)) == [world.window.id, 99])
        #expect(policy.exclusions(for: .window(world.window)) == [99])
    }
}

private struct CaptureSyntheticWorld {
    let display = CoreCaptureSurface(id: 1, bounds: CGRect(x: -80, y: 10, width: 64, height: 48),
        pixelWidth: 64, pixelHeight: 48, generation: UUID())
    let other = CoreCaptureSurface(id: 2, bounds: CGRect(x: -16, y: 10, width: 96, height: 48),
        pixelWidth: 192, pixelHeight: 96, generation: UUID())
    let window = CoreCaptureWindow(id: 50, processID: 123, bounds: CGRect(x: -70, y: 20, width: 64, height: 48), generation: UUID())
    let limits = CoreCaptureLimits(maximumPixels: 1024 * 1024, maximumDimension: 1024)
    let policy = CoreCapturePolicy()
    func target(_ mode: CoreCaptureMode) -> CoreCaptureTarget {
        switch mode {
        case .display: .display(display)
        case .window: .window(window)
        case .region: .region(bounds: CGRect(x: -70, y: 20, width: 20, height: 20), surfaces: [display])
        }
    }
    func provider() -> CoreSyntheticCaptureProvider {
        CoreSyntheticCaptureProvider(displays: [display, other], windows: [window]) { request in
            [try Self.frame(request)]
        }
    }
    static func frame(_ request: CoreCaptureRequest) throws -> CoreCapturePixels {
        let rect: CGRect
        let width: Int, height: Int
        switch request.target {
        case .display(let value): rect = value.bounds; width = value.pixelWidth; height = value.pixelHeight
        case .window(let value): rect = value.bounds; width = Int(value.bounds.width); height = Int(value.bounds.height)
        case .region(let bounds, let surfaces):
            rect = bounds
            guard let surface = surfaces.first else { throw CoreCaptureError.invalidTarget }
            width = Int(bounds.width * Double(surface.pixelWidth) / surface.bounds.width)
            height = Int(bounds.height * Double(surface.pixelHeight) / surface.bounds.height)
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CoreCaptureError.budget }
        context.setFillColor(CGColor(gray: 0.4, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw CoreCaptureError.invalidResult }
        let x = Double(width) / rect.width, y = Double(height) / rect.height
        let transform = CGAffineTransform(a: x, b: 0, c: 0, d: y, tx: -rect.minX * x, ty: -rect.minY * y)
        let nativeID: UInt32
        let isWindow: Bool
        switch request.target {
        case .display(let display): nativeID = display.id; isWindow = false
        case .window(let window): nativeID = window.id; isWindow = true
        case .region(_, let surfaces): nativeID = surfaces[0].id; isWindow = false
        }
        let piece = CoreCapturePixelPiece(nativeID: nativeID, isWindow: isWindow, coordinateSpace: .sourcePointsTopLeft, sourceRect: rect,
            outputRect: CGRect(x: 0, y: 0, width: width, height: height), transform: transform,
            sourceScaleX: x, sourceScaleY: y)
        return .init(id: UUID(), image: image, capturedAt: Date(), outputPixelsPerPoint: x, pieces: [piece])
    }
}

private actor DelayedCaptureProvider: CoreCaptureProvider {
    let barrier: CoreSearchBarrier
    private(set) var captureCount = 0
    init(barrier: CoreSearchBarrier) { self.barrier = barrier }
    func capture(_ request: CoreCaptureRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CoreCapturedBatch {
        captureCount += 1; barrier.pause()
        return .init(request: request, frames: [try CaptureSyntheticWorld.frame(request)])
    }
}

import CoreGraphics
import Foundation

struct CoreSCKDisplayFact: Equatable, Sendable {
    let id: UInt32
    let bounds: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    func surface(generation: UUID) -> CoreCaptureSurface {
        .init(id: id, bounds: bounds, pixelWidth: pixelWidth, pixelHeight: pixelHeight, generation: generation)
    }
}
struct CoreSCKWindowFact: Equatable, Sendable {
    let id: UInt32
    let processID: Int32
    let identityFrame: CGRect
    let captureContentRect: CGRect
    let nativeScale: Double
    let pixelWidth: Int
    let pixelHeight: Int
    func window(generation: UUID) -> CoreCaptureWindow {
        .init(id: id, processID: processID, bounds: identityFrame, generation: generation)
    }
    var hasConsistentGeometry: Bool {
        let values = [identityFrame.minX, identityFrame.minY, identityFrame.width, identityFrame.height,
            identityFrame.maxX, identityFrame.maxY, captureContentRect.minX, captureContentRect.minY,
            captureContentRect.width, captureContentRect.height, captureContentRect.maxX, captureContentRect.maxY]
        guard values.allSatisfy(\.isFinite), identityFrame.width > 0, identityFrame.height > 0,
              captureContentRect.width > 0, captureContentRect.height > 0, nativeScale.isFinite, nativeScale > 0,
              let expectedWidth = Int(exactly: ceil(captureContentRect.width * nativeScale)),
              let expectedHeight = Int(exactly: ceil(captureContentRect.height * nativeScale)) else { return false }
        return pixelWidth > 0 && pixelHeight > 0 && pixelWidth == expectedWidth && pixelHeight == expectedHeight
    }
}
struct CoreSCKDirectoryFacts: Equatable, Sendable {
    let displays: [CoreSCKDisplayFact]
    let windows: [CoreSCKWindowFact]
}
struct CoreSCKCaptureDirectorySnapshot: Equatable, Sendable {
    let generation: UUID
    let surfaces: [CoreCaptureSurface]
    let windows: [CoreCaptureWindow]
    fileprivate let facts: CoreSCKDirectoryFacts
    fileprivate init(facts: CoreSCKDirectoryFacts) {
        let generation = UUID()
        self.generation = generation; self.facts = facts
        surfaces = facts.displays.map { $0.surface(generation: generation) }
        windows = facts.windows.map { $0.window(generation: generation) }
    }
}
enum CoreSCKCaptureDirectoryFailure: Error, Equatable, Sendable {
    case permissionRequired, invalidDirectory, staleSnapshot
}
enum CoreSCKFrameRequest: Equatable, Sendable {
    case display(CoreSCKDisplayFact, captureBounds: CGRect, excludedWindowIDs: [UInt32])
    case window(CoreSCKWindowFact)
    var localSourceRect: CGRect? {
        guard case .display(let display, let captureBounds, _) = self else { return nil }
        return captureBounds.offsetBy(dx: -display.bounds.minX, dy: -display.bounds.minY)
    }
}

/// 注入边界只替换平台观察和像素获取；没有权限请求、持久化或自动选择目标的方法。
@MainActor protocol CoreSCKCaptureBackend: AnyObject {
    func validateRuntime() throws
    func permissionGranted() -> Bool
    func readSources() async throws -> CoreSCKDirectoryFacts
    func capture(_ request: CoreSCKFrameRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CGImage
}

extension CoreSCKCaptureBackend {
    func validateRuntime() throws {}
}

/// 初始化不触及系统目录；只有明确load/执行才检查现有许可并读取来源。
@MainActor final class CoreSCKCaptureDirectory {
    private let backend: any CoreSCKCaptureBackend
    private var current: CoreSCKCaptureDirectorySnapshot?
    init(backend: (any CoreSCKCaptureBackend)? = nil) {
        self.backend = backend ?? CoreSCKSystemCaptureBackend()
    }
    func permissionGranted() -> Bool { backend.permissionGranted() }

    func load() async throws -> CoreSCKCaptureDirectorySnapshot {
        try backend.validateRuntime()
        guard backend.permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        let facts = try Self.checked(try await backend.readSources())
        guard backend.permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        let snapshot = CoreSCKCaptureDirectorySnapshot(facts: facts)
        current = snapshot
        return snapshot
    }

    func frameRequests(snapshot: CoreSCKCaptureDirectorySnapshot, target: CoreCaptureTarget,
                       policy: CoreCapturePolicy) throws -> [CoreSCKFrameRequest] {
        try validateSnapshot(snapshot)
        switch target {
        case .display(let surface):
            guard snapshot.surfaces.contains(surface), let fact = snapshot.facts.displays.first(where: { $0.id == surface.id }) else {
                throw CoreCaptureError.targetChanged
            }
            return [.display(fact, captureBounds: fact.bounds, excludedWindowIDs: policy.exclusions(for: target))]
        case .window(let window):
            guard snapshot.windows.contains(window), let fact = snapshot.facts.windows.first(where: { $0.id == window.id }) else {
                throw CoreCaptureError.targetChanged
            }
            return [.window(fact)]
        case .region(let bounds, let surfaces):
            guard Self.valid(bounds), !surfaces.isEmpty, Set(surfaces.map(\.id)).count == surfaces.count else {
                throw CoreCaptureError.invalidTarget
            }
            let expected = snapshot.surfaces.filter { $0.bounds.intersects(bounds) }
            guard !expected.isEmpty, Set(surfaces.map(\.id)) == Set(expected.map(\.id)), surfaces.allSatisfy(snapshot.surfaces.contains) else {
                throw CoreCaptureError.targetChanged
            }
            return try surfaces.map { surface in
                guard let fact = snapshot.facts.displays.first(where: { $0.id == surface.id }) else { throw CoreCaptureError.targetUnavailable }
                return .display(fact, captureBounds: bounds.intersection(fact.bounds), excludedWindowIDs: policy.exclusions(for: target))
            }
        }
    }

    func revalidate(snapshot: CoreSCKCaptureDirectorySnapshot, target: CoreCaptureTarget,
                    policy: CoreCapturePolicy) async throws {
        let requests = try frameRequests(snapshot: snapshot, target: target, policy: policy)
        try backend.validateRuntime()
        guard backend.permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        let live = try Self.checked(try await backend.readSources())
        try validateSnapshot(snapshot)
        guard backend.permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        if case .region = target, live.displays != snapshot.facts.displays { throw CoreCaptureError.targetChanged }
        for request in requests {
            switch request {
            case .display(let expected, _, let exclusions):
                guard let actual = live.displays.first(where: { $0.id == expected.id }) else { throw CoreCaptureError.targetUnavailable }
                guard actual == expected else { throw CoreCaptureError.targetChanged }
                for id in exclusions {
                    guard let control = live.windows.first(where: { $0.id == id }),
                          control.processID == ProcessInfo.processInfo.processIdentifier else { throw CoreCaptureError.invalidTarget }
                }
            case .window(let expected):
                guard let actual = live.windows.first(where: { $0.id == expected.id }) else { throw CoreCaptureError.targetUnavailable }
                guard actual == expected else { throw CoreCaptureError.targetChanged }
            }
        }
    }

    func capture(_ request: CoreSCKFrameRequest, snapshot: CoreSCKCaptureDirectorySnapshot,
                 limits: CoreCaptureLimits, cancellation: CoreCaptureCancellation) async throws -> CGImage {
        try validateSnapshot(snapshot); try cancellation.check()
        try backend.validateRuntime()
        guard backend.permissionGranted() else { throw CoreSCKCaptureDirectoryFailure.permissionRequired }
        return try await backend.capture(request, limits: limits, cancellation: cancellation)
    }

    private func validateSnapshot(_ snapshot: CoreSCKCaptureDirectorySnapshot) throws {
        guard current == snapshot else { throw CoreSCKCaptureDirectoryFailure.staleSnapshot }
    }
    private static func checked(_ facts: CoreSCKDirectoryFacts) throws -> CoreSCKDirectoryFacts {
        guard Set(facts.displays.map(\.id)).count == facts.displays.count,
              Set(facts.windows.map(\.id)).count == facts.windows.count,
              facts.displays.allSatisfy({ $0.id != 0 && valid($0.bounds) && $0.pixelWidth > 0 && $0.pixelHeight > 0 }),
              facts.windows.allSatisfy({ $0.id != 0 && $0.processID > 0 && $0.hasConsistentGeometry }) else {
            throw CoreSCKCaptureDirectoryFailure.invalidDirectory
        }
        return .init(displays: facts.displays.sorted { $0.id < $1.id }, windows: facts.windows.sorted { $0.id < $1.id })
    }
    private static func valid(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.width, rect.height, rect.maxX, rect.maxY].allSatisfy(\.isFinite) && rect.width > 0 && rect.height > 0
    }
}

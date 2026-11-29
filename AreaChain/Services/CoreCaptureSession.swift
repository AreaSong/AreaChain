import CoreContracts
import Foundation
import Observation

/// 这里只持有运行时捕获成果；重启恢复必须消费共享包journal，不能从这个内存字典推导。
@MainActor @Observable final class CoreCaptureSession {
    private let provider: (any CoreCaptureProvider)?
    private let limits: CoreCaptureLimits
    private(set) var captures: [UUID: CoreCapturedBatch] = [:]
    private(set) var published: [UUID: [ObjectRef]] = [:]
    private(set) var active: UUID?
    private(set) var diagnostic: CoreSCKCaptureDiagnostic?
    private(set) var state: CoreCaptureSessionState = .idle
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private var cancellation: CoreCaptureCancellation?
    @ObservationIgnored private var submissions: [UUID: CoreCapturePublication] = [:]
    private var generation = UUID()
    private var isRetired = false
    var hasSource: Bool { !isRetired && provider != nil }
    var current: CoreCapturedBatch? { active.flatMap { captures[$0] } }
    init(provider: (any CoreCaptureProvider)?, limits: CoreCaptureLimits) { self.provider = provider; self.limits = limits }

    func retire() {
        isRetired = true
        generation = UUID()
        cancellation?.cancel()
        captures = [:]; published = [:]; submissions = [:]; active = nil; state = .idle
    }

    func capture(target: CoreCaptureTarget, policy: CoreCapturePolicy, provider: (any CoreCaptureProvider)? = nil,
                 origin: CoreCaptureOrigin = .synthetic) throws {
        guard !isRetired, let provider = provider ?? self.provider else { throw CoreCaptureError.unavailable }
        guard work == nil else { throw CoreCaptureError.busy }
        let request = CoreCaptureRequest(id: UUID(), target: target, policy: policy, origin: origin)
        let token = CoreCaptureCancellation(), job = UUID()
        generation = job; cancellation = token; active = request.id; diagnostic = nil; state = .capturing
        let limits = self.limits
        work = Task { [weak self] in
            guard let self else { return }
            defer { self.work = nil; self.cancellation = nil }
            do {
                let result = try await provider.capture(request, limits: limits, cancellation: token)
                guard self.generation == job, !token.isCancelled else { return }
                guard result.request == request, !result.frames.isEmpty,
                      Set(result.frames.map(\.id)).count == result.frames.count else { throw CoreCaptureError.invalidResult }
                for frame in result.frames { try limits.validate(width: frame.image.width, height: frame.image.height) }
                self.captures[request.id] = result; self.state = .captured
            } catch {
                guard self.generation == job else { return }
                self.diagnostic = error as? CoreSCKCaptureDiagnostic
                self.state = token.isCancelled ? .cancelled : .failed(Self.failure(error))
            }
        }
    }
    func cancel() {
        guard !isRetired, state == .capturing else { return }
        generation = UUID(); cancellation?.cancel(); state = .cancelled
    }

    func discard(_ id: UUID) throws {
        guard !isRetired, work == nil, submissions[id] == nil else { throw CoreCaptureError.busy }
        captures.removeValue(forKey: id)
        if active == id { active = nil; state = .idle }
    }

    /// 回调由资源会话准备一次，必须闭包冻结原请求；这里不实现第二套持久准备对象。
    func installPublication(for capture: UUID, operations: [CoreResourceSaveOperation],
                            submit: @escaping @MainActor () async throws -> [ObjectRef],
                            resolveAndRetry: @escaping @MainActor () async throws -> [ObjectRef]) throws {
        guard !isRetired, work == nil, let batch = captures[capture], submissions[capture] == nil,
              operations.count == batch.frames.count, Set(operations.map(\.object)).count == operations.count else {
            throw CoreCaptureError.unpreparedPublication
        }
        submissions[capture] = .init(operations: operations, submit: submit, retry: resolveAndRetry)
    }
    func publish(_ capture: UUID, retry: Bool = false) throws {
        guard !isRetired, work == nil, var value = submissions[capture], captures[capture] != nil else {
            throw CoreCaptureError.unpreparedPublication
        }
        if !retry && value.started { throw CoreCaptureError.uncertainPublication }
        value.started = true; submissions[capture] = value; state = .publishing
        let action = retry ? value.retry : value.submit
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let objects = try await action()
                guard !self.isRetired else { return }
                guard objects == value.operations.map(\.object) else { throw CoreCaptureError.invalidResult }
                self.published[capture] = objects; self.state = .published
            } catch { if !self.isRetired { self.state = .publicationUnknown } }
        }
    }
    private static func failure(_ error: any Error) -> CoreCaptureError {
        if error as? CoreSCKCaptureDirectoryFailure == .permissionRequired { return .permissionRequired }
        if error as? CoreSCKCaptureDirectoryFailure == .staleSnapshot { return .targetChanged }
        return (error as? CoreSCKCaptureDiagnostic)?.failure ?? (error as? CoreCaptureError) ?? .unavailable
    }
}

enum CoreCaptureSessionState: Equatable { case idle, capturing, captured, cancelled, publishing, published, publicationUnknown, failed(CoreCaptureError) }

private struct CoreCapturePublication {
    let operations: [CoreResourceSaveOperation]
    let submit: @MainActor () async throws -> [ObjectRef]
    let retry: @MainActor () async throws -> [ObjectRef]
    var started = false
}

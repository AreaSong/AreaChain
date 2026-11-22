import Darwin
import Foundation

/// DNS的系统调用未提供取消。仅允许一个系统读取在途，迟到值不会触发连接。
enum CoreBookmarkSystemNames {
    private static let worker = DispatchQueue(label: "AreaChain.bookmark.addresses", qos: .utility)
    private static let slots = DispatchSemaphore(value: 1)

    static func resolve(_ host: String, deadline: ContinuousClock.Instant) async throws -> [CoreBookmarkAddress] {
        let wait = try CoreBookmarkNIOTransport.remaining(deadline).nanoseconds
        let delivery = CoreBookmarkDNSDelivery()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delivery.install(continuation)
                guard slots.wait(timeout: .now()) == .success else {
                    delivery.finish(.failure(CoreBookmarkFetchError.unavailable))
                    return
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .nanoseconds(Int(wait))) {
                    delivery.finish(.failure(CoreBookmarkFetchError.timedOut))
                }
                worker.async {
                    defer { slots.signal() }
                    if !delivery.isFinished { delivery.finish(Result { try addresses(host) }) }
                }
            }
        } onCancel: {
            delivery.finish(.failure(CancellationError()))
        }
    }

    private static func addresses(_ host: String) throws -> [CoreBookmarkAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        hints.ai_flags = AI_NUMERICSERV
        var first: UnsafeMutablePointer<addrinfo>?
        // 末尾根点阻断设备的DNS搜索后缀，应用的Host和TLS身份仍使用原验证名。
        guard getaddrinfo(host + ".", "0", &hints, &first) == 0, let first else { throw CoreBookmarkFetchError.unavailable }
        defer { freeaddrinfo(first) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first, result: [CoreBookmarkAddress] = []
        while let info = cursor?.pointee {
            guard let address = info.ai_addr.flatMap({ CoreBookmarkAddress($0) }), result.count < 32 else {
                throw CoreBookmarkFetchError.deniedAddress
            }
            result.append(address)
            cursor = info.ai_next
        }
        return result
    }

    static func localAddresses() throws -> Set<CoreBookmarkAddress> {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw CoreBookmarkFetchError.unavailable }
        defer { freeifaddrs(first) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first, values: Set<CoreBookmarkAddress> = []
        while let interface = cursor?.pointee {
            if let raw = interface.ifa_addr, let address = CoreBookmarkAddress(raw) {
                values.insert(address)
                if let mapped = address.mappedIPv4 { values.insert(mapped) }
            }
            cursor = interface.ifa_next
        }
        return values
    }
}

private final class CoreBookmarkDNSDelivery: @unchecked Sendable {
    typealias Match = Result<[CoreBookmarkAddress], Error>
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[CoreBookmarkAddress], Error>?
    private var outcome: Match?

    var isFinished: Bool { lock.withLock { outcome != nil } }

    func install(_ value: CheckedContinuation<[CoreBookmarkAddress], Error>) {
        let finished = lock.withLock {
            if outcome == nil { continuation = value }
            return outcome
        }
        if let finished { value.resume(with: finished) }
    }

    func finish(_ value: Match) {
        let waiting = lock.withLock { () -> CheckedContinuation<[CoreBookmarkAddress], Error>? in
            guard outcome == nil else { return nil }
            outcome = value
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: value)
    }
}

import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import Security

/// 平台适配器只接受已批准数值地址。应用与合成QA装配均不启用这个工厂。
enum CoreBookmarkNIOTransport {
    private static let trustWorker = DispatchQueue(label: "AreaChain.bookmark.trust", qos: .utility)
    private static let trustSlots = DispatchSemaphore(value: 1)
    static func client() -> CoreBookmarkHTTP {
        .init(resolve: { host, deadline in try await CoreBookmarkSystemNames.resolve(host, deadline: deadline) },
            localAddresses: { try CoreBookmarkSystemNames.localAddresses() },
            exchange: { hop, limit, deadline in try await exchange(hop, limit: limit, deadline: deadline) })
    }

    private static func exchange(_ hop: CoreBookmarkApprovedHop, limit: Int, deadline: ContinuousClock.Instant) async throws -> CoreBookmarkResponse {
        try Task.checkCancellation()
        guard hop.address.isPublic, try !CoreBookmarkSystemNames.localAddresses().contains(hop.address) else {
            throw CoreBookmarkFetchError.deniedAddress
        }
        let target = try SocketAddress(ipAddress: hop.address.literal, port: hop.url.port)
        let timeout = try remaining(deadline)
        let security = hop.url.secure ? try tlsContext() : nil
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let result = loop.makePromise(of: CoreBookmarkResponse.self)
        let response = CoreBookmarkNIOResponse(result: result, limit: limit, deadline: deadline)
        let lifetime = CoreBookmarkConnectionLifetime()
        let bootstrap = ClientBootstrap(group: loop)
            .connectTimeout(timeout)
            .channelOption(ChannelOptions.recvAllocator, value: FixedSizeRecvByteBufferAllocator(capacity: 16 * 1024))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    guard lifetime.register(channel) else { throw CancellationError() }
                    if let security {
                        try channel.pipeline.syncOperations.addHandler(tls(for: hop.url, context: security, deadline: deadline))
                    }
                    try channel.pipeline.syncOperations.addHTTPClientHandlers(decoderLimitConfiguration: headerLimits())
                    try channel.pipeline.syncOperations.addHandler(response)
                }
            }
        do {
            return try await withTaskCancellationHandler {
                let channel = try await bootstrap.connect(to: target).get()
                defer { channel.close(promise: nil) }
                return try await request(hop, channel: channel, result: result.futureResult, deadline: deadline)
            } onCancel: {
                lifetime.cancel()
            }
        } catch {
            _ = try? await loop.submit { response.terminate(error) }.get()
            throw error
        }
    }

    private static func request(_ hop: CoreBookmarkApprovedHop, channel: Channel, result: EventLoopFuture<CoreBookmarkResponse>,
                                deadline: ContinuousClock.Instant) async throws -> CoreBookmarkResponse {
        try Task.checkCancellation()
        _ = try remaining(deadline)
        guard let peer = channel.remoteAddress, let address = peer.ipAddress.flatMap(CoreBookmarkAddress.init),
              address == hop.address, peer.port == hop.url.port else { throw CoreBookmarkFetchError.deniedAddress }
        channel.write(HTTPClientRequestPart.head(requestHead(for: hop.url)), promise: nil)
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        return try await result.get()
    }

    static func requestHead(for url: CoreBookmarkHTTPAddress) -> HTTPRequestHead {
        let headers = HTTPHeaders([("Host", url.authority), ("Accept-Encoding", "identity"), ("Connection", "close")])
        return .init(version: .http1_1, method: .GET, uri: url.requestTarget, headers: headers)
    }

    static func headerLimits() -> NIOHTTPDecoderLimitConfiguration {
        var limits = NIOHTTPDecoderLimitConfiguration()
        limits.maxHeaderListSize = CoreBookmarkOfflineBudget.headers
        limits.maxHeaderFieldSize = 8 * 1024
        limits.maxHeaderFieldCount = 128
        return limits
    }

    static func tlsContext() throws -> NIOSSLContext {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.minimumTLSVersion = .tlsv12
        configuration.certificateVerification = .fullVerification
        configuration.applicationProtocols = ["http/1.1"]
        return try NIOSSLContext(configuration: configuration)
    }

    static func tls(for url: CoreBookmarkHTTPAddress, context: NIOSSLContext? = nil,
                    deadline: ContinuousClock.Instant = ContinuousClock().now.advanced(by: CoreBookmarkOfflineBudget.time)) throws -> NIOSSLClientHandler {
        try NIOSSLClientHandler(context: context ?? tlsContext(), serverHostname: url.numeric == nil ? url.host : nil,
            customVerificationCallback: { certificates, promise in
                guard ContinuousClock().now < deadline, trustSlots.wait(timeout: .now()) == .success else {
                    promise.succeed(.failed)
                    return
                }
                trustWorker.async {
                    defer { trustSlots.signal() }
                    let accepted = ContinuousClock().now < deadline && verify(certificates, host: url.host) && ContinuousClock().now < deadline
                    promise.succeed(accepted ? .certificateVerified : .failed)
                }
            })
    }

    static func verify(_ certificates: [NIOSSLCertificate], host: String) -> Bool {
        guard let trust = offlineTrust(certificates, host: host) else { return false }
        // 使用系统信用根及本地信任事实，不为该请求向证书指向的服务器另发网络操作。
        return SecTrustEvaluateWithError(trust, nil)
    }

    static func offlineTrust(_ certificates: [NIOSSLCertificate], host: String) -> SecTrust? {
        guard !certificates.isEmpty, certificates.count <= 16 else { return nil }
        let chain = certificates.compactMap { certificate -> SecCertificate? in
            guard let der = try? certificate.toDERBytes(), der.count <= 64 * 1024 else { return nil }
            return SecCertificateCreateWithData(nil, Data(der) as CFData)
        }
        guard chain.count == certificates.count else { return nil }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        guard let revocation = SecPolicyCreateRevocation(kSecRevocationUseAnyAvailableMethod | kSecRevocationNetworkAccessDisabled) else {
            return nil
        }
        var value: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, [policy, revocation] as CFArray, &value) == errSecSuccess, let trust = value,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess else { return nil }
        return trust
    }

    static func remaining(_ deadline: ContinuousClock.Instant) throws -> TimeAmount {
        let wait = ContinuousClock().now.duration(to: deadline)
        guard wait > .zero else { throw CoreBookmarkFetchError.timedOut }
        let components = min(wait, CoreBookmarkOfflineBudget.time).components
        return .nanoseconds(components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000)
    }
}

final class CoreBookmarkNIOResponse: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPClientResponsePart

    private let result: EventLoopPromise<CoreBookmarkResponse>
    private let limit: Int
    private let deadline: ContinuousClock.Instant
    private var head: CoreBookmarkResponse?
    private var body = Data()
    private var timeout: Scheduled<Void>?
    private var finished = false

    init(result: EventLoopPromise<CoreBookmarkResponse>, limit: Int, deadline: ContinuousClock.Instant) {
        self.result = result
        self.limit = limit
        self.deadline = deadline
    }

    func handlerAdded(context: ChannelHandlerContext) {
        do {
            timeout = context.eventLoop.scheduleTask(in: try CoreBookmarkNIOTransport.remaining(deadline)) { [weak self, channel = context.channel] in
                self?.finish(.failure(CoreBookmarkFetchError.timedOut), channel: channel)
            }
        } catch { finish(.failure(error), channel: context.channel) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !finished else { return }
        do {
            switch unwrapInboundIn(data) {
            case .head(let value): try receive(value, channel: context.channel)
            case .body(var chunk):
                guard head != nil, chunk.readableBytes <= limit - body.count, let bytes = chunk.readBytes(length: chunk.readableBytes) else {
                    throw CoreBookmarkFetchError.tooLarge
                }
                body.append(contentsOf: bytes)
            case .end:
                guard let head else { throw CoreBookmarkFetchError.unsupportedResponse }
                if let length = try head.field("content-length"), Int(length) != body.count {
                    throw CoreBookmarkFetchError.unsupportedResponse
                }
                finish(.success(.init(status: head.status, headers: head.headers, bytes: body)), channel: context.channel)
            }
        } catch { finish(.failure(error), channel: context.channel) }
    }

    private func receive(_ value: HTTPResponseHead, channel: Channel) throws {
        guard head == nil else { throw CoreBookmarkFetchError.unsupportedResponse }
        let status = Int(value.status.code)
        let fields = Dictionary(grouping: value.headers, by: { $0.name.lowercased() }).mapValues { $0.map(\.value) }
        let response = CoreBookmarkResponse(status: status, headers: fields, bytes: Data())
        if [301, 302, 303, 307, 308].contains(status) {
            finish(.success(response), channel: channel)
            return
        }
        guard status == 200 else { throw CoreBookmarkFetchError.unsupportedResponse }
        let transfer = try response.field("transfer-encoding")?.lowercased()
        if let length = try response.field("content-length") {
            guard transfer == nil, let size = Int(length), size >= 0, size <= limit else { throw CoreBookmarkFetchError.tooLarge }
        } else if transfer != "chunked" { throw CoreBookmarkFetchError.unsupportedResponse }
        if let coding = try response.field("content-encoding"), coding.lowercased() != "identity" {
            throw CoreBookmarkFetchError.unsupportedResponse
        }
        head = response
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(CoreBookmarkFetchError.unavailable), channel: context.channel)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(CoreBookmarkFetchError.unavailable), channel: context.channel)
    }

    func handlerRemoved(context: ChannelHandlerContext) { terminate(CoreBookmarkFetchError.unavailable) }

    /// 连接尚未激活或初始化中断时没有 channelInactive；同一个事件环结算原承诺。
    func terminate(_ error: Error) { finish(.failure(error), channel: nil) }

    private func finish(_ value: Result<CoreBookmarkResponse, Error>, channel: Channel?) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        result.completeWith(value)
        channel?.close(promise: nil)
    }
}

private final class CoreBookmarkConnectionLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: Channel?
    private var cancelled = false

    func register(_ value: Channel) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            channel = value
            return true
        }
    }

    func cancel() {
        let active = lock.withLock {
            cancelled = true
            defer { channel = nil }
            return channel
        }
        active?.close(promise: nil)
    }
}

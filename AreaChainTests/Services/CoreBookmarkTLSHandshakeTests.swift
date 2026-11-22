import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import NIOSSL
import Security
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow))
struct CoreBookmarkTLSHandshakeTests {
    @Test func inMemoryPeersCompleteTLSAndReadHTTPOnlyAfterTrustSucceeds() throws {
        let identity = try BookmarkTLSFixture()
        let pair = try BookmarkEmbeddedTLS(identity: identity, host: BookmarkTLSFixture.host)
        defer { pair.close() }
        pair.sendRequest()
        try pair.pump()

        let clientVersion = try pair.client.pipeline.syncOperations.nioSSL_tlsVersion()
        let serverVersion = try pair.server.pipeline.syncOperations.nioSSL_tlsVersion()
        #expect(clientVersion != nil && clientVersion == serverVersion)
        let peer = try pair.client.pipeline.syncOperations.nioSSL_peerCertificate()
        let peerBytes = try peer?.toDERBytes(), expectedBytes = try identity.leaf.toDERBytes()
        #expect(peerBytes == expectedBytes)
        let request = try pair.readRequest()
        #expect(request.hasPrefix("GET /archive?edition=1 HTTP/1.1\r\n"))
        #expect(request.lowercased().contains("\r\nhost: archive.example.test\r\n"))
        #expect(pair.received.result == nil)

        let body = "Verified offline body"
        _ = try pair.server.writeOutbound(ByteBuffer(string:
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"))
        try pair.pump()
        let delivered = try #require(pair.received.result)
        let response = try delivered.get()
        #expect(response.status == 200 && response.bytes == Data(body.utf8))
    }

    @Test func relatedCertificateCannotAuthorizeAnotherHostOrSendHTTP() throws {
        let identity = try BookmarkTLSFixture()
        let pair = try BookmarkEmbeddedTLS(identity: identity, host: "different.example.test")
        defer { pair.close() }
        pair.sendRequest()
        do { try pair.pump() }
        catch { try #require(!pair.client.isActive) }

        let request = try pair.readRequest()
        #expect(request.isEmpty)
        let delivered = try #require(pair.received.result)
        #expect(throws: CoreBookmarkFetchError.self) { try delivered.get() }
        #expect(!pair.client.isActive)
    }
}

private struct BookmarkTLSFixture {
    static let host = "archive.example.test"

    let leaf: NIOSSLCertificate
    let issuer: SecCertificate
    let privateKey: NIOSSLPrivateKey

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-EmbeddedTLS-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let config = """
            [req]
            distinguished_name = dn
            [dn]
            [test_ca]
            basicConstraints = critical,CA:true
            keyUsage = critical,keyCertSign,cRLSign
            [test_leaf]
            basicConstraints = critical,CA:false
            keyUsage = critical,digitalSignature,keyEncipherment
            extendedKeyUsage = serverAuth
            subjectAltName = DNS:archive.example.test
            """
        try config.write(to: root.appendingPathComponent("openssl.cnf"), atomically: true, encoding: .utf8)
        try Self.openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "3", "-config", "openssl.cnf",
                         "-extensions", "test_ca", "-subj", "/CN=AreaChain Embedded TLS Test CA", "-keyout", "ca.key", "-out", "ca.pem"], in: root)
        try Self.openssl(["req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256", "-config", "openssl.cnf",
                         "-subj", "/CN=" + Self.host, "-keyout", "leaf.key", "-out", "leaf.csr"], in: root)
        try Self.openssl(["x509", "-req", "-sha256", "-days", "3", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                         "-set_serial", "1", "-extfile", "openssl.cnf", "-extensions", "test_leaf", "-out", "leaf.pem"], in: root)
        leaf = try NIOSSLCertificate(file: root.appendingPathComponent("leaf.pem").path, format: .pem)
        let cert = try NIOSSLCertificate(file: root.appendingPathComponent("ca.pem").path, format: .pem)
        let der = try cert.toDERBytes()
        issuer = try #require(SecCertificateCreateWithData(nil, Data(der) as CFData))
        privateKey = try NIOSSLPrivateKey(file: root.appendingPathComponent("leaf.key").path, format: .pem)
    }

    private static func openssl(_ arguments: [String], in directory: URL) throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        command.arguments = arguments
        command.currentDirectoryURL = directory
        command.environment = ["OPENSSL_CONF": directory.appendingPathComponent("openssl.cnf").path]
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        try #require(command.terminationStatus == 0, Comment(rawValue: arguments.first ?? "openssl"))
    }
}

private final class BookmarkEmbeddedTLS {
    private let eventLoop = EmbeddedEventLoop()
    let client: EmbeddedChannel
    let server: EmbeddedChannel
    let received = BookmarkTLSResult()
    private let address: CoreBookmarkHTTPAddress

    init(identity: BookmarkTLSFixture, host: String) throws {
        address = try CoreBookmarkHTTPAddress("https://" + host + "/archive?edition=1")
        client = EmbeddedChannel(loop: eventLoop)
        server = EmbeddedChannel(loop: eventLoop)
        var serverConfig = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(identity.leaf)], privateKey: .privateKey(identity.privateKey))
        serverConfig.minimumTLSVersion = .tlsv12
        serverConfig.applicationProtocols = ["http/1.1"]
        try server.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: try NIOSSLContext(configuration: serverConfig)))
        try client.pipeline.syncOperations.addHandler(
            NIOSSLClientHandler(context: try CoreBookmarkNIOTransport.tlsContext(), serverHostname: host,
                customVerificationCallback: { certificates, promise in
                    // 仅此测试产生的SecTrust使用临时CA，产品始终由系统决定信任锚。
                    guard let trust = CoreBookmarkNIOTransport.offlineTrust(certificates, host: host),
                          SecTrustSetAnchorCertificates(trust, [identity.issuer] as CFArray) == errSecSuccess,
                          SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else {
                        promise.succeed(.failed)
                        return
                    }
                    promise.succeed(SecTrustEvaluateWithError(trust, nil) ? .certificateVerified : .failed)
                }))
        try client.pipeline.syncOperations.addHTTPClientHandlers(decoderLimitConfiguration: CoreBookmarkNIOTransport.headerLimits())
        let result = eventLoop.makePromise(of: CoreBookmarkResponse.self)
        let observation = received
        result.futureResult.whenComplete { observation.result = $0 }
        let deadline = ContinuousClock().now.advanced(by: .seconds(5))
        try client.pipeline.syncOperations.addHandler(CoreBookmarkNIOResponse(result: result, limit: 512, deadline: deadline))
        try server.connect(to: SocketAddress(ipAddress: "93.184.216.35", port: 50_001)).wait()
        try client.connect(to: SocketAddress(ipAddress: "93.184.216.34", port: 443)).wait()
    }

    func sendRequest() {
        // 真实连接会在握手验证完成前缓冲请求，因此不能等待写入承诺才开始交换密文。
        client.write(HTTPClientRequestPart.head(CoreBookmarkNIOTransport.requestHead(for: address)), promise: nil)
        client.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
    }

    func pump() throws {
        for _ in 0..<64 {
            eventLoop.run()
            let outgoing = try transfer(from: client, to: server)
            let returning = try transfer(from: server, to: client)
            if !outgoing && !returning { return }
        }
        Issue.record("TLS fixture did not become idle after 64 message exchanges")
    }

    private func transfer(from source: EmbeddedChannel, to destination: EmbeddedChannel) throws -> Bool {
        var moved = false
        while let frame = try source.readOutbound(as: ByteBuffer.self) {
            if destination.isActive { _ = try destination.writeInbound(frame) }
            moved = true
        }
        return moved
    }

    func readRequest() throws -> String {
        var request = ""
        while let content = try server.readInbound(as: ByteBuffer.self) {
            request += String(decoding: content.readableBytesView, as: UTF8.self)
        }
        return request
    }

    func close() {
        _ = try? client.finish(acceptAlreadyClosed: true)
        _ = try? server.finish(acceptAlreadyClosed: true)
    }
}

// 回调和断言均由同一个EmbeddedEventLoop驱动。
private final class BookmarkTLSResult: @unchecked Sendable {
    var result: Result<CoreBookmarkResponse, Error>?
}

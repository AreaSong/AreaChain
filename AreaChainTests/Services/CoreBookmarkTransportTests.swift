import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import NIOSSL
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow))
struct CoreBookmarkTransportTests {
    @Test func publicAddressApprovalRejectsMixedDNSPrivateRedirectAndLocallyAssignedAddresses() async throws {
        let allowed = try #require(CoreBookmarkAddress("93.184.216.34")), privateAddress = try #require(CoreBookmarkAddress("10.0.0.5"))
        #expect(allowed.isPublic && !privateAddress.isPublic)
        for text in ["::ffff:93.184.216.34", "2002:0a00:1::1", "3fff:aa::1", "127.0.0.1", "100.64.1.2", "169.254.169.254"] {
            #expect(CoreBookmarkAddress(text)?.isPublic == false)
        }
        #expect(throws: CoreBookmarkFetchError.self) { try CoreBookmarkHTTPAddress("https://home.arpa/") }
        let observed = BookmarkTransportObservation()
        let deadline = ContinuousClock().now.advanced(by: .seconds(5))
        let invalid = CoreBookmarkHTTP(resolve: { _, _ in [allowed, privateAddress] }, localAddresses: { [] }, exchange: { _, _, _ in
            await observed.note()
            throw CoreBookmarkFetchError.unavailable
        })
        await #expect(throws: CoreBookmarkFetchError.self) { try await invalid.fetch("https://fixture.example/asset", limit: 50, deadline: deadline) }
        let local = CoreBookmarkHTTP(resolve: { _, _ in [allowed] }, localAddresses: { [allowed] }, exchange: invalid.exchange)
        await #expect(throws: CoreBookmarkFetchError.self) { try await local.fetch("https://fixture.example/asset", limit: 50, deadline: deadline) }
        #expect(await observed.count == 0)

        let redirect = CoreBookmarkHTTP(resolve: { _, _ in [allowed] }, localAddresses: { [] }, exchange: { hop, _, _ in
            #expect(hop.address == allowed && hop.url.authority == "fixture.example")
            await observed.note()
            return .init(status: 302, headers: ["location": ["https://127.0.0.1/never"]], bytes: Data())
        })
        await #expect(throws: CoreBookmarkFetchError.self) { try await redirect.fetch("https://fixture.example/asset", limit: 50, deadline: deadline) }
        #expect(await observed.count == 1)
    }

    @Test func embeddedTLSClientHelloCarriesOriginalNameWhileTestPeerIsNumeric() throws {
        let url = try CoreBookmarkHTTPAddress("https://archive.example.test/data")
        let tls = try CoreBookmarkNIOTransport.tls(for: url)
        let channel = EmbeddedChannel(handler: tls)
        defer { _ = try? channel.finish(acceptAlreadyClosed: true) }
        try channel.connect(to: SocketAddress(ipAddress: "93.184.216.34", port: 443)).wait()
        let available = try channel.readOutbound(as: ByteBuffer.self)
        let hello = try #require(available)
        let bytes = Data(hello.readableBytesView)
        #expect(bytes.range(of: Data("archive.example.test".utf8)) != nil)
        #expect(!CoreBookmarkNIOTransport.verify([], host: url.host))
    }

    @Test func actualOfflineSystemTrustRejectsAnUntrustedCertificateChain() throws {
        // 由独立测试生成的自签公开证书，不携带密钥，不写系统信任设置。
        let der = try #require(Data(base64Encoded: """
            MIICujCCAaICCQD+MA1Uqr7JTTANBgkqhkiG9w0BAQsFADAfMR0wGwYDVQQDDBRhcmNoaXZlLmV4
            YW1wbGUudGVzdDAeFw0yNjExMjIxNjM1MDRaFw0zNjExMTkxNjM1MDRaMB8xHTAbBgNVBAMMFGFy
            Y2hpdmUuZXhhbXBsZS50ZXN0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAxtXIYIS0
            LwLCKYdGDQr1YdQngB2w+aL7cXZsRo2PFehJ0woM2DjKVPbIaVqe0PO5o5gX3CU8jK/hCRR8ZVF2
            LQrZ6Np5ngDrAfpjNpjx2Ywv/Osde1MD6Aqb6XcEFedLj96d0xhhgVgLWtjvHvCYzH0vaVTWD+70
            Qc7YHuv5D5kiLD3lMk/kXw3jkEDGHz25LHTIDAklez3xIE1tnA3yEG7jGUBwkOC7aLnfMOpSxwbs
            99RoPdYS8+2XX+lj4UlAExYhSKhGGIjjwe4ocOykDjughx/5nnHAwGVF/ZXX2avm5qhL+tHCbEpu
            pP276bXCVzgMCTZVH0B+aa3jHXjuXwIDAQABMA0GCSqGSIb3DQEBCwUAA4IBAQBHXlgFX9+/3uHG
            ia0/lpVAoO2rzhX2j25WbFi88B0j1nOCRX8kA7PEKFN8pzLBB8CBablUDnbbnlTpA5YSyz87fgv9
            IldgBAskLE+sbCZ9HVMPzgkApWomhv4ur74dvpflNw2UVYjTPRbtjXTa100xuElfMkGTYmHE1et0
            DwAr7NNk4IYmRVZamkmtgxeIHPQMta+ueVwnAq9iI0LwhgkHp40FJCTeq6vZtOYfCN1eY/MiNWDa
            Xx/YYxH1NtDsLK5p6R1KAOXxZqnh1odBK+zBxKH0sZNmtvFLYHqk8dv6GMttDB3+sKLpGnWS3O1u
            Ow0bPKnk4XPYjJdPnccWqolf
            """, options: .ignoreUnknownCharacters))
        let certificate = try NIOSSLCertificate(bytes: [UInt8](der), format: .der)
        #expect(!CoreBookmarkNIOTransport.verify([certificate], host: "archive.example.test"))
    }

    @Test func channelSetupFailureSettlesTheUninstalledResponseExactlyOnce() throws {
        let loop = EmbeddedEventLoop()
        let result = loop.makePromise(of: CoreBookmarkResponse.self)
        let response = CoreBookmarkNIOResponse(result: result, limit: 2, deadline: ContinuousClock().now)
        response.terminate(CancellationError())
        response.terminate(CoreBookmarkFetchError.unavailable)
        #expect(throws: CancellationError.self) { try result.futureResult.wait() }
    }

    @Test func embeddedHTTPRejectsUnframedSuccessAndStopsReadingAtTheRedirectHead() throws {
        let invalid = try observe("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nUnframed")
        guard case .failure = invalid else { Issue.record("Unframed success passed"); return }
        let redirected = try observe("HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 80000\r\n\r\n")
        guard case .success(let response) = redirected else { Issue.record("Redirect was not returned at the header"); return }
        #expect(response.status == 302 && response.bytes.isEmpty && response.headers["location"] == ["/next"])
        let malformed = try observe("HTTP/1.1 200 OK\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n")
        guard case .failure = malformed else { Issue.record("Conflicting framing passed"); return }
    }

    private func observe(_ response: String) throws -> Result<CoreBookmarkResponse, Error> {
        let channel = EmbeddedChannel()
        let result = channel.eventLoop.makePromise(of: CoreBookmarkResponse.self)
        try channel.pipeline.syncOperations.addHTTPClientHandlers(decoderLimitConfiguration: CoreBookmarkNIOTransport.headerLimits())
        try channel.pipeline.syncOperations.addHandler(CoreBookmarkNIOResponse(
            result: result, limit: 16, deadline: ContinuousClock().now.advanced(by: .seconds(5))))
        try channel.connect(to: SocketAddress(ipAddress: "93.184.216.34", port: 80)).wait()
        defer { _ = try? channel.finish(acceptAlreadyClosed: true) }
        _ = try channel.writeOutbound(HTTPClientRequestPart.head(.init(version: .http1_1, method: .GET, uri: "/")))
        _ = try channel.writeOutbound(HTTPClientRequestPart.end(nil))
        _ = try? channel.writeInbound(ByteBuffer(string: response))
        return Result { try result.futureResult.wait() }
    }
}

private actor BookmarkTransportObservation {
    private(set) var count = 0
    func note() { count += 1 }
}

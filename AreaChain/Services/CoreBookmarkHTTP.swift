import Domain
import Foundation

enum CoreBookmarkFetchError: Error, Sendable {
    case deniedAddress, invalidAddress, unavailable, unsupportedResponse, tooLarge, timedOut, unregisteredFixture
}

struct CoreBookmarkResponse: Sendable {
    let status: Int
    let headers: [String: [String]]
    let bytes: Data

    func field(_ name: String) throws -> String? {
        guard let all = headers[name] else { return nil }
        guard all.count == 1 else { throw CoreBookmarkFetchError.unsupportedResponse }
        return all[0]
    }
}

struct CoreBookmarkFetched: Sendable {
    let finalURL: URL
    let mediaType: String
    let bytes: Data
    let transferredBytes: Int
}

enum CoreBookmarkOfflineBudget {
    static let headers = 32 * 1024
    static let document = 2 * 1024 * 1024
    static let image = 2 * 1024 * 1024
    static let totalImages = 12 * 1024 * 1024
    static let imagePixels = 16_000_000
    static let imageCount = BookmarkOfflineSnapshot.retainedImageLimit
    static let observedImages = BookmarkOfflineSnapshot.imagePositionLimit
    static let documentNodes = 12_000
    static let blocks = 1_200
    static let redirects = 5
    static let time: Duration = .seconds(45)

    static func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock().now < deadline else { throw CoreBookmarkFetchError.timedOut }
    }
}

struct CoreBookmarkHTTP: Sendable {
    typealias Resolve = @Sendable (_ host: String, _ deadline: ContinuousClock.Instant) async throws -> [CoreBookmarkAddress]
    typealias LocalAddresses = @Sendable () throws -> Set<CoreBookmarkAddress>
    typealias Exchange = @Sendable (_ hop: CoreBookmarkApprovedHop, _ limit: Int, _ deadline: ContinuousClock.Instant) async throws -> CoreBookmarkResponse

    let resolve: Resolve
    let localAddresses: LocalAddresses
    let exchange: Exchange

    func fetch(_ source: String, limit: Int, deadline: ContinuousClock.Instant) async throws -> CoreBookmarkFetched {
        var url = try CoreBookmarkHTTPAddress(source)
        var visited: Set<String> = []
        var remaining = limit
        for _ in 0...CoreBookmarkOfflineBudget.redirects {
            try Task.checkCancellation()
            guard ContinuousClock().now < deadline else { throw CoreBookmarkFetchError.timedOut }
            guard visited.insert(url.wireURL.absoluteString).inserted else { throw CoreBookmarkFetchError.unsupportedResponse }
            let hop = try await approve(url, deadline: deadline)
            let response = try await exchange(hop, remaining, deadline)
            try verify(response, limit: remaining, deadline: deadline)
            remaining -= response.bytes.count
            if [301, 302, 303, 307, 308].contains(response.status) {
                guard let location = try response.field("location"),
                      let target = URL(string: location, relativeTo: url.wireURL)?.absoluteURL else {
                    throw CoreBookmarkFetchError.unsupportedResponse
                }
                let next = try CoreBookmarkHTTPAddress(target.absoluteString)
                guard !url.secure || next.secure else { throw CoreBookmarkFetchError.deniedAddress }
                url = next
                continue
            }
            guard response.status == 200, let media = try response.field("content-type"), !response.bytes.isEmpty else {
                throw CoreBookmarkFetchError.unsupportedResponse
            }
            return .init(finalURL: url.provenanceURL, mediaType: media, bytes: response.bytes, transferredBytes: limit - remaining)
        }
        throw CoreBookmarkFetchError.unsupportedResponse
    }

    private func approve(_ url: CoreBookmarkHTTPAddress, deadline: ContinuousClock.Instant) async throws -> CoreBookmarkApprovedHop {
        let values: [CoreBookmarkAddress]
        if let numeric = url.numeric { values = [numeric] }
        else { values = try await resolve(url.host, deadline) }
        try Task.checkCancellation()
        guard ContinuousClock().now < deadline else { throw CoreBookmarkFetchError.timedOut }
        let own = try localAddresses()
        guard let choice = values.first, values.count <= 32, values.allSatisfy({ $0.isPublic && !own.contains($0) }) else {
            throw CoreBookmarkFetchError.deniedAddress
        }
        return .init(url: url, address: choice)
    }

    private func verify(_ response: CoreBookmarkResponse, limit: Int, deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock().now < deadline else { throw CoreBookmarkFetchError.timedOut }
        let headers = response.headers.reduce(0) { sum, field in
            sum + field.value.reduce(0) { $0 + field.key.utf8.count + $1.utf8.count + 4 }
        }
        guard response.bytes.count <= limit, headers <= CoreBookmarkOfflineBudget.headers else { throw CoreBookmarkFetchError.tooLarge }
        if let encoding = try response.field("content-encoding"), encoding.lowercased() != "identity" {
            throw CoreBookmarkFetchError.unsupportedResponse
        }
    }
}

/// 连接只接逐跳策略已核的名称和地址。选择后不再让传输层自行查找名字。
struct CoreBookmarkApprovedHop: Sendable {
    let url: CoreBookmarkHTTPAddress
    let address: CoreBookmarkAddress

    fileprivate init(url: CoreBookmarkHTTPAddress, address: CoreBookmarkAddress) {
        self.url = url
        self.address = address
    }
}

struct CoreBookmarkHTTPAddress: Sendable {
    let wireURL: URL
    let provenanceURL: URL
    let host: String
    let port: Int
    let secure: Bool
    let numeric: CoreBookmarkAddress?

    var authority: String {
        let name = host.contains(":") ? "[" + host + "]" : host
        return port == (secure ? 443 : 80) ? name : name + ":" + String(port)
    }

    var requestTarget: String {
        let components = URLComponents(url: wireURL, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath ?? ""
        let query = components?.percentEncodedQuery.map { "?" + $0 } ?? ""
        return (path.isEmpty ? "/" : path) + query
    }

    init(_ text: String) throws {
        guard text.utf8.count <= 8_192, BookmarkSnapshot.isWebAddress(text),
              let input = URLComponents(string: text)?.url,
              var canonical = URLComponents(url: input, resolvingAgainstBaseURL: false),
              let scheme = canonical.scheme?.lowercased(),
              let encoded = canonical.encodedHost else { throw CoreBookmarkFetchError.invalidAddress }
        var authority = encoded.lowercased()
        if authority.hasPrefix("["), authority.hasSuffix("]") { authority = String(authority.dropFirst().dropLast()) }
        if authority.hasSuffix(".") { authority.removeLast() }
        numeric = CoreBookmarkAddress(authority)
        if numeric == nil, !Self.validDNS(authority) { throw CoreBookmarkFetchError.deniedAddress }
        host = authority
        secure = scheme == "https"
        port = canonical.port ?? (secure ? 443 : 80)
        provenanceURL = input
        canonical.fragment = nil
        guard let url = canonical.url else { throw CoreBookmarkFetchError.invalidAddress }
        wireURL = url
    }

    private static func validDNS(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, name.utf8.count <= 253, let top = labels.last,
              top.utf8.contains(where: { (97...122).contains($0) }),
              !["local", "localhost", "internal", "lan", "onion"].contains(String(top)),
              name != "home.arpa", !name.hasSuffix(".home.arpa") else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }
}

import Foundation

/// 独立QA只认识这一组明确登记的网页夹具。它没有系统解析或套接字调用。
enum CoreBookmarkOfflineFixture {
    static let address = "https://reading-fixture.areachain.example/article"
    static let imageAddress = "https://reading-fixture.areachain.example/illustration.png"

    static func client() -> CoreBookmarkHTTP? {
#if AREACHAIN_QA
        CoreBookmarkHTTP(resolve: { host, _ in
            guard host == "reading-fixture.areachain.example", let example = CoreBookmarkAddress("93.184.216.34") else {
                throw CoreBookmarkFetchError.unregisteredFixture
            }
            return [example]
        }, localAddresses: { [] }, exchange: { hop, _, _ in
            switch hop.url.wireURL.absoluteString {
            case address:
                let body = """
                    <article><h1>Offline fixture · 离线示例</h1><p>A saved paragraph · 已保存段落</p>
                    <img src="/illustration.png" alt="Tiny illustration">
                    <img src="/omitted.png" alt="Unavailable illustration"></article>
                    """
                return .init(status: 200, headers: ["content-type": ["text/html; charset=utf-8"]], bytes: Data(body.utf8))
            case imageAddress:
                let png = Data(base64Encoded: """
            iVBORw0KGgoAAAANSUhEUgAAAGAAAABACAYAAADlNHIOAAAAsklEQVR4nO3RsRGAMAwEQVdB
            ozRJRBFUQAemBgKNfuwNPpdux/28s3LHeUUt7d+RdhAAAAAAAAAAAAAAAAAAAAAAAICgZQMA
            AEDUQQAAAAAAAAAAAAAAAACwPEB3wNWCAgAAAAAAAAAAAAAAAAAAAAAA7AywW9C/9wMAACDq
            IAAAAAAAAAAAAAAAAAAAIGjpAAAAEHVQd3AAAdEBBA0AAAAAAAAAAABACYCgvQMAAACAxn0o
            vIUN0ZBt9gAAAABJRU5ErkJggg==
            """, options: .ignoreUnknownCharacters)
                guard let png else { throw CoreBookmarkFetchError.unregisteredFixture }
                return .init(status: 200, headers: ["content-type": ["image/png"]], bytes: png)
            default: throw CoreBookmarkFetchError.unregisteredFixture
            }
        })
#else
        nil
#endif
    }
}

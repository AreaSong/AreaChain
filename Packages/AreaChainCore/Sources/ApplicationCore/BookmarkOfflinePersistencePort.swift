import CoreContracts
import Domain

/// 先登记显式动作，冻结 URL、收藏修订及拟产生的离线版本。
public struct BookmarkOfflineIntent: Equatable, Sendable {
    public let request: CommitRequestRef
    public let source: BookmarkSnapshot
    public let version: ContentVersionRef

    public init(request: CommitRequestRef, source: BookmarkSnapshot, version: ContentVersionRef) throws {
        guard request.library == source.reference.object.library, version.object == source.reference.object,
              !source.isRecycled else { throw BookmarkOfflineError.invalidRequest }
        self.request = request
        self.source = source
        self.version = version
    }
}

/// 每个成功图片位置保留完整的原资源请求，重试只使用这份清单和已暂存字节。
public struct BookmarkOfflinePreparation: Equatable, Sendable {
    public let intent: BookmarkOfflineIntent
    public let snapshot: BookmarkOfflineSnapshot
    public let assets: [LocalResourceRequest]

    public init(intent: BookmarkOfflineIntent, snapshot: BookmarkOfflineSnapshot, assets: [LocalResourceRequest]) throws {
        let expected = snapshot.images.compactMap { image -> ContentVersionRef? in
            if case .retained(let reference) = image.outcome { return reference }; return nil
        }
        let actual = try assets.map { asset -> ContentVersionRef in
            guard asset.reference != intent.request, asset.reference.library == intent.request.library,
                  case .create(let value) = asset.mutation, value.content.mediaType.hasPrefix("image/"),
                  value.metadata.createdAt == snapshot.capturedAt else { throw BookmarkOfflineError.invalidRequest }
            return value.content.reference
        }
        guard intent.version == snapshot.version, snapshot.source == intent.source.reference,
              snapshot.originalURL.utf8.elementsEqual(intent.source.url.utf8),
              actual == expected, Set(actual.map(\.object)).count == actual.count,
              Set(assets.map(\.reference)).count == assets.count else { throw BookmarkOfflineError.invalidRequest }
        self.intent = intent
        self.snapshot = snapshot
        self.assets = assets
    }
}

public enum BookmarkOfflineJournal: Equatable, Sendable {
    case awaitingContent(BookmarkOfflineIntent)
    case prepared(BookmarkOfflinePreparation)
    case published(BookmarkOfflinePreparation, CommitID)
}

public struct BookmarkOfflinePage: Equatable, Sendable {
    public let versions: [BookmarkOfflineSnapshot]
    public let next: ContentRevision?
    public init(versions: [BookmarkOfflineSnapshot], next: ContentRevision?) { self.versions = versions; self.next = next }
}

public protocol BookmarkOfflinePersistencePort: Sendable {
    func beginBookmarkOffline(_ intent: BookmarkOfflineIntent) throws -> BookmarkOfflineJournal
    func prepareBookmarkOffline(_ preparation: BookmarkOfflinePreparation) throws -> BookmarkOfflineJournal
    func publishBookmarkOffline(_ request: CommitRequestRef) throws -> CommitOutcome<BookmarkOfflineSnapshot>
    func readBookmarkOfflineJournal(_ request: CommitRequestRef) throws -> BookmarkOfflineJournal?
    func bookmarkOfflineRequests(for bookmark: ObjectRef) throws -> [CommitRequestRef]
    func readBookmarkOffline(_ version: ContentVersionRef) throws -> BookmarkOfflineSnapshot?
    func requestForBookmarkOfflineVersion(_ version: ContentVersionRef) throws -> CommitRequestRef?
    func listBookmarkOffline(_ bookmark: ObjectRef, limit: Int, after: ContentRevision?) throws -> BookmarkOfflinePage
}

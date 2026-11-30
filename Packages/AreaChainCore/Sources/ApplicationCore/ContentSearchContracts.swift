import CoreContracts
import Domain
import Foundation

/// 搜索对象/命中预算不用于跳过存储准入，也不成为显示页大小或数据权限。
public struct ContentSearchBudget: Equatable, Sendable {
    public let maxObjects: Int
    public let maxMatches: Int
    public init(maxObjects: Int = 10_000, maxMatches: Int = 2_000) { self.maxObjects = maxObjects; self.maxMatches = maxMatches }
}

public struct ContentSearchRequest: Equatable, Sendable {
    public let query: ContentSearchQuery
    public let budget: ContentSearchBudget
    public init(query: ContentSearchQuery, budget: ContentSearchBudget = .init()) { self.query = query; self.budget = budget }
}

public enum ContentSearchLocation: Equatable, Sendable { case object, title, notes, url, body(BodyLocation) }
public enum ContentSearchLimit: Equatable, Sendable { case objectBudget, matchBudget }
public enum ContentSearchStatus: Equatable, Sendable { case complete, partial(ContentSearchLimit), cancelled }
public enum ContentSearchError: Error, Equatable, Sendable {
    case invalidQuery, invalidBudget, invalidPageSize, queryMismatch, cursorMismatch, staleHit, unknownHit, invalidLocation, cancelled, unavailableTag
}

public struct ContentSearchHit: Equatable, Sendable {
    public let object: ObjectRevisionRef
    public let kind: ContentSearchObjectKind
    public let title: String?
    public let documentVersion: ContentVersionRef?
    public let resourceVersion: ContentVersionRef?
    public let locations: [ContentSearchLocation]
    public let preview: String
    package init(object: ObjectRevisionRef, kind: ContentSearchObjectKind, title: String?, documentVersion: ContentVersionRef?,
                 locations: [ContentSearchLocation], preview: String, resourceVersion: ContentVersionRef? = nil) {
        self.object = object; self.kind = kind; self.title = title; self.documentVersion = documentVersion
        self.locations = locations; self.preview = preview
        self.resourceVersion = resourceVersion
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.object == rhs.object && lhs.kind == rhs.kind && RecordMetadata.literalTitleEqual(lhs.title, rhs.title) &&
            lhs.documentVersion == rhs.documentVersion && lhs.resourceVersion == rhs.resourceVersion &&
            lhs.locations == rhs.locations && lhs.preview.utf8.elementsEqual(rhs.preview.utf8)
    }
}

/// 仅绑定内存查询结果，不是持久游标或访问凭据。
public struct ContentSearchCursor: Equatable, Sendable {
    fileprivate let snapshotID: UUID
    fileprivate let query: ContentSearchQuery
    fileprivate let offset: Int
}

public struct ContentSearchPage: Equatable, Sendable {
    public let items: [ContentSearchHit]
    public let next: ContentSearchCursor?
}

public struct ContentSearchSnapshot: Equatable, Sendable {
    public let id: UUID
    public let query: ContentSearchQuery
    public let status: ContentSearchStatus
    public let scannedObjects: Int
    package let hits: [ContentSearchHit]
    package let readStamp: ListReadStamp?
    package let collectionOrigin: ObjectRevisionRef?
    package let pipelineWitness: PipelineSearchWitness?
    public var knownCount: Int { hits.count }

    package init(id: UUID = UUID(), query: ContentSearchQuery, hits: [ContentSearchHit], status: ContentSearchStatus, scannedObjects: Int,
                 readStamp: ListReadStamp? = nil, collectionOrigin: ObjectRevisionRef? = nil, pipelineWitness: PipelineSearchWitness? = nil) {
        self.id = id; self.query = query; self.hits = hits; self.status = status; self.scannedObjects = scannedObjects
        self.readStamp = readStamp
        self.collectionOrigin = collectionOrigin
        self.pipelineWitness = pipelineWitness
    }
    public func page(query: ContentSearchQuery, after cursor: ContentSearchCursor? = nil, limit: Int) throws -> ContentSearchPage {
        guard (1...200).contains(limit) else { throw ContentSearchError.invalidPageSize }
        guard query == self.query else { throw ContentSearchError.queryMismatch }
        if let cursor {
            guard cursor.snapshotID == id, cursor.query == query, (0...hits.count).contains(cursor.offset) else {
                throw ContentSearchError.cursorMismatch
            }
        }
        let start = cursor?.offset ?? 0, end = min(start + limit, hits.count)
        return .init(items: Array(hits[start..<end]),
            next: end < hits.count ? .init(snapshotID: id, query: query, offset: end) : nil)
    }
    public func hit(for reference: ObjectRef) -> ContentSearchHit? { hits.first { $0.object.object == reference } }
    public func completeHits(of kind: ContentSearchObjectKind) -> [ContentSearchHit]? {
        guard status == .complete else { return nil }
        return hits.filter { $0.kind == kind }
    }
}

/// 一次搜索的协作取消；不向外提供数据库闭包或通用任务运行时。
public final class ContentSearchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true }
    package func check() throws { if isCancelled { throw ContentSearchError.cancelled } }
}

public struct ContentSearchOpened: Equatable, Sendable {
    public let hit: ContentSearchHit
    /// nil表示没有正文投影：合法无说明任务或独立resource投影，不能补造正文/ContentRevision。
    public let location: LocatedDocumentSnapshot?
    public let resource: ResourceRead?
    public let bookmark: BookmarkSnapshot?
    public let bookmarkOffline: BookmarkOfflineSnapshot?
    package init(hit: ContentSearchHit, location: LocatedDocumentSnapshot?, resource: ResourceRead? = nil,
                 bookmark: BookmarkSnapshot? = nil, bookmarkOffline: BookmarkOfflineSnapshot? = nil) {
        self.hit = hit; self.location = location; self.resource = resource; self.bookmark = bookmark
        self.bookmarkOffline = bookmarkOffline
    }
}

public protocol ContentSearchPort: Sendable {
    func search(_ request: ContentSearchRequest, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot
    func searchPage(_ snapshot: ContentSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) throws -> ContentSearchPage
    func verifySearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws
    func openSearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef,
                       location: ContentSearchLocation) throws -> ContentSearchOpened
}

extension ContentSearchPort {
    public func verifySearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws {
        throw ContentSearchError.staleHit
    }

    public func searchPage(_ snapshot: ContentSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) throws -> ContentSearchPage {
        guard !snapshot.query.hasFilters else { throw ContentSearchError.cursorMismatch }
        return try snapshot.page(query: snapshot.query, after: cursor, limit: limit)
    }
}

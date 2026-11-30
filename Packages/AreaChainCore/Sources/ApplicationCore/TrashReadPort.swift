import CoreContracts
import Domain
import Foundation

public enum TrashSort: String, CaseIterable, Hashable, Sendable { case recent, name }

public struct TrashQuery: Equatable, Sendable {
    public let text: ContentSearchQuery
    public let kind: ContentSearchObjectKind?
    public let sort: TrashSort

    public init(text: ContentSearchQuery, kind: ContentSearchObjectKind? = nil, sort: TrashSort = .recent) {
        self.text = text
        self.kind = kind
        self.sort = sort
    }
}

public struct TrashListItem: Equatable, Sendable {
    public let kind: ContentSearchObjectKind
    public let tombstone: ObjectRevisionRef
    public let name: String?
    public let recycledAt: Instant

    package init(kind: ContentSearchObjectKind, tombstone: ObjectRevisionRef, name: String?, recycledAt: Instant) {
        self.kind = kind
        self.tombstone = tombstone
        self.name = name
        self.recycledAt = recycledAt
    }
}

public struct TrashCursor: Equatable, Sendable {
    package struct Position: Equatable, Sendable {
        package let group: Int
        package let name: Data
        package let object: ObjectID
        package let recycledAt: Instant

        package init(group: Int, name: Data, object: ObjectID, recycledAt: Instant) {
            self.group = group; self.name = name; self.object = object; self.recycledAt = recycledAt
        }
    }

    package let query: TrashQuery
    package let stamp: ListReadStamp
    package let position: Position

    package init(query: TrashQuery, stamp: ListReadStamp, position: Position) {
        self.query = query; self.stamp = stamp; self.position = position
    }
}

public struct TrashReadPage: Equatable, Sendable {
    public let items: [TrashListItem]
    public let next: TrashCursor?

    package init(items: [TrashListItem], next: TrashCursor?) {
        self.items = items; self.next = next
    }
}

public enum TrashTarget: Equatable, Sendable {
    case object(ObjectRef, kind: ContentSearchObjectKind?)
    case name(String, kind: ContentSearchObjectKind)
}

public enum TrashReadError: Error, Equatable, Sendable {
    case invalidQuery, staleCursor, missingTombstone, ambiguousName
}

/// 统一墓碑查询只提供定位。检查和恢复仍由对象所属端口复核。
public protocol TrashReadPort: Sendable {
    func readTrashPage(_ query: TrashQuery, limit: Int, scanLimit: Int, after: TrashCursor?) throws -> TrashReadPage
    func readTrashTarget(_ target: TrashTarget) throws -> TrashListItem
}

import CoreContracts
import Foundation

public struct TrashQuery: Equatable, Sendable {
    public let text: ContentSearchQuery
    public let kind: ContentSearchObjectKind?

    public init(text: ContentSearchQuery, kind: ContentSearchObjectKind? = nil) {
        self.text = text
        self.kind = kind
    }
}

public struct TrashListItem: Equatable, Sendable {
    public let kind: ContentSearchObjectKind
    public let tombstone: ObjectRevisionRef
    public let name: String?

    package init(kind: ContentSearchObjectKind, tombstone: ObjectRevisionRef, name: String?) {
        self.kind = kind
        self.tombstone = tombstone
        self.name = name
    }
}

public struct TrashCursor: Equatable, Sendable {
    package struct Position: Equatable, Sendable {
        package let group: Int
        package let name: Data
        package let object: ObjectID

        package init(group: Int, name: Data, object: ObjectID) {
            self.group = group; self.name = name; self.object = object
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

import CoreContracts
import Foundation

public enum LibraryTagError: Error, Equatable, Sendable {
    case invalidName, nameTaken, unavailable, staleRevision, invalidPage
}

public struct LibraryTag: Equatable, Sendable {
    public let reference: ObjectRevisionRef
    public let name: String
    public let isRecycled: Bool
    public var key: String { Self.key(for: name) }

    public static func key(for name: String) -> String { TagName.normalizedKey(name).precomposedStringWithCanonicalMapping }

    public init(reference: ObjectRevisionRef, name: String, isRecycled: Bool = false) throws {
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !TagName.normalizedKey(display).isEmpty, display.utf8.count <= 512 else { throw LibraryTagError.invalidName }
        self.reference = reference
        self.name = display
        self.isRecycled = isRecycled
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.isRecycled == rhs.isRecycled && lhs.name.utf8.elementsEqual(rhs.name.utf8)
    }
}

public enum TagMemberKind: String, Hashable, Sendable, Codable, CaseIterable {
    case task, record, resource, bookmark, collection
}

public struct TagMemberRef: Hashable, Sendable {
    public let object: ObjectRef
    public let kind: TagMemberKind
    public init(object: ObjectRef, kind: TagMemberKind) { self.object = object; self.kind = kind }
}

public struct TagMembership: Equatable, Sendable {
    public let tag: ObjectRef
    public let member: TagMemberRef
    public let id: RelationID
    public let revision: ObjectRevision
    public let isLinked: Bool

    public init(tag: ObjectRef, member: TagMemberRef, id: RelationID, revision: ObjectRevision, isLinked: Bool) {
        self.tag = tag; self.member = member; self.id = id; self.revision = revision; self.isLinked = isLinked
    }
}

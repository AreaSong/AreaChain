import CoreContracts
import Foundation

public enum ContentSearchObjectKind: String, CaseIterable, Hashable, Sendable {
    case task, record, resource, collection, bookmark, tag
}

/// 保存查询时只保存这些条件。执行预算、命中及游标属于单次读取。
public struct ContentSearchQuery: Equatable, Sendable {
    public static let maximumDirectTags = 32
    public let library: LibraryID
    public let text: String
    public let localeIdentifier: String
    public let types: Set<ContentSearchObjectKind>?
    public let directTags: Set<ObjectRef>

    public init(library: LibraryID, text: String, localeIdentifier: String = Locale.current.identifier,
                types: Set<ContentSearchObjectKind>? = nil, directTags: Set<ObjectRef> = []) {
        self.library = library
        self.text = text
        self.localeIdentifier = localeIdentifier
        self.types = types
        self.directTags = directTags
    }

    public var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var hasFilters: Bool { types != nil || !directTags.isEmpty }
    public var hasConditions: Bool { hasText || hasFilters }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.library == rhs.library && lhs.text.utf8.elementsEqual(rhs.text.utf8) &&
            lhs.localeIdentifier.utf8.elementsEqual(rhs.localeIdentifier.utf8) &&
            lhs.types == rhs.types && lhs.directTags == rhs.directTags
    }
}

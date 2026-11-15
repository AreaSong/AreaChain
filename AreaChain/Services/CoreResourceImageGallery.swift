import ApplicationCore
import CoreContracts
import Foundation

/// 顺序与游标属于打开图片时的来源；换查询或刷新列表不能重解释旧导航。
struct CoreResourceImageGallery {
    enum Origin {
        case single
        case resources(generation: UUID, next: ObjectID?)
        case search(snapshot: ContentSearchSnapshot, next: ContentSearchCursor?, pageSize: Int)
    }
    let id: UUID
    let library: LibraryID
    var references: [ContentVersionRef]
    var origin: Origin

    init(library: LibraryID, references: [ContentVersionRef], origin: Origin) {
        id = UUID(); self.library = library; self.references = references; self.origin = origin
    }
    var hasMore: Bool {
        switch origin {
        case .single: false
        case .resources(_, let next): next != nil
        case .search(_, let next, _): next != nil
        }
    }
    func resolving(_ reference: ContentReference, displayed: ContentVersionRef) -> Self {
        var value = self
        if case .current = reference,
           let index = value.references.firstIndex(where: { $0.object == displayed.object }) {
            value.references[index] = displayed
        }
        guard value.references.contains(displayed) else {
            return .init(library: library, references: [displayed], origin: .single)
        }
        return value
    }
    mutating func append(_ values: [ContentVersionRef]) throws {
        guard values.allSatisfy({ $0.object.library == library }), Set(values).count == values.count,
              Set(values).isDisjoint(with: Set(references)) else { throw CoreResourceFailure.invalidInput }
        references += values
    }
}

import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreCollectionCreateDraft {
    let id = UUID()
    let object: ObjectRef
    var title: String
    init(library: LibraryID, title: String = "") { object = .init(library: library, object: .fresh()); self.title = title }
}
@MainActor @Observable final class CoreCollectionEditDraft {
    let id = UUID()
    var baseline: ManualCollectionSnapshot
    var title: String
    init(_ value: ManualCollectionSnapshot) { baseline = value; title = value.title }
    var isDirty: Bool { !title.utf8.elementsEqual(baseline.title.utf8) }
}
enum CoreCollectionFailure: Error { case busy, invalidInput, unresolved, dirtyDraft, deleted }

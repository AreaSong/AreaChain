import ApplicationCore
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

extension CoreCollectionsSession {
    func idle() throws { guard work == nil else { throw CoreCollectionFailure.busy } }

    func match(_ value: ManualCollectionSnapshot, lookup: CollectionTargetLookup) throws {
        switch lookup {
        case .reference(let object): guard value.reference.object == object else { throw CoreCollectionFailure.invalidInput }
        case .name(let name): guard value.title.utf8.elementsEqual(name.utf8) else { throw CoreCollectionFailure.invalidInput }
        }
    }

    func inspectRecycled(_ lookup: CollectionTargetLookup, expected: ObjectRevision?, beforePresent: () throws -> Void) throws {
        try idle()
        let current = try port.readCollectionRestoreTarget(lookup)
        try match(current, lookup: lookup)
        guard expected.map({ $0 == current.reference.revision }) != false, current.isDeleted, current.protection == .ordinary else {
            throw CoreCollectionFailure.invalidInput
        }
        try beforePresent()
        inspectedTombstone = current
        inspectionID = UUID()
    }

    func restored(_ old: ManualCollectionSnapshot, revision: ObjectRevision, time: Instant) throws -> ManualCollectionSnapshot {
        try .init(reference: .init(object: old.reference.object, revision: revision), title: old.title,
            createdAt: old.createdAt, modifiedAt: time, protection: old.protection, members: old.members)
    }

}

import CoreContracts
import Domain

package struct PreparedCollectionChange {
    package let snapshot: CollectionSnapshot
    package let changed: Bool
}
package enum CollectionPreparation {
    package static func apply(_ mutation: LocalCollectionMutation, current: CollectionSnapshot?) throws -> PreparedCollectionChange {
        switch mutation {
        case .create(let value):
            guard current == nil else { throw CollectionValidation.duplicateIdentity }
            guard !value.isDeleted else { throw CollectionValidation.invalidMutation }
            guard value.protection == .ordinary else { throw CollectionValidation.unsupportedProtection }
            return .init(snapshot: value, changed: true)
        case .replace(let value, let expected):
            let old = try existing(current, expected: expected)
            guard value.reference.object == old.reference.object, value.createdAt == old.createdAt, value.kind == old.kind,
                  !value.isDeleted, value.modifiedAt.value >= old.modifiedAt.value else { throw CollectionValidation.invalidMutation }
            if let query = value.query, let original = old.query,
               !query.localeIdentifier.utf8.elementsEqual(original.localeIdentifier.utf8) {
                throw CollectionValidation.invalidMutation
            }
            guard value.protection == .ordinary else { throw CollectionValidation.unsupportedProtection }
            guard !value.title.utf8.elementsEqual(old.title.utf8) || value.contents != old.contents else {
                return .init(snapshot: old, changed: false)
            }
            guard value.reference.revision != expected else { throw CollectionValidation.invalidMutation }
            return .init(snapshot: value, changed: true)
        case .delete(let change): return try lifecycle(change, deleted: true, current: current)
        case .restore(let change): return try lifecycle(change, deleted: false, current: current)
        }
    }

    private static func lifecycle(_ change: CollectionDeletion, deleted: Bool,
                                  current: CollectionSnapshot?) throws -> PreparedCollectionChange {
        guard current?.reference.object == change.object else { throw CollectionValidation.invalidMutation }
        let old = try existing(current, expected: change.expectedRevision, active: false)
        if old.isDeleted == deleted { return .init(snapshot: old, changed: false) }
        guard change.newRevision != change.expectedRevision, change.modifiedAt.value >= old.modifiedAt.value else {
            throw CollectionValidation.invalidMutation
        }
        return try .init(snapshot: .init(reference: .init(object: change.object, revision: change.newRevision), title: old.title,
            createdAt: old.createdAt, modifiedAt: change.modifiedAt, protection: old.protection, isDeleted: deleted, contents: old.contents), changed: true)
    }
    private static func existing(_ current: CollectionSnapshot?, expected: ObjectRevision, active: Bool = true) throws -> CollectionSnapshot {
        guard let current else { throw CollectionValidation.missingCollection }
        guard current.reference.revision == expected else { throw CollectionValidation.staleRevision }
        guard !active || !current.isDeleted else { throw CollectionValidation.deletedCollection }
        guard current.protection == .ordinary else { throw CollectionValidation.unsupportedProtection }
        return current
    }
}

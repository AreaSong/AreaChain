import CoreContracts
import Domain

package struct PreparedCollectionChange {
    package let snapshot: ManualCollectionSnapshot
    package let changed: Bool
}
package enum CollectionPreparation {
    package static func apply(_ mutation: LocalCollectionMutation, current: ManualCollectionSnapshot?) throws -> PreparedCollectionChange {
        switch mutation {
        case .create(let value):
            guard current == nil else { throw CollectionValidation.duplicateIdentity }
            guard !value.isDeleted else { throw CollectionValidation.invalidMutation }
            guard value.protection == .ordinary else { throw CollectionValidation.unsupportedProtection }
            return .init(snapshot: value, changed: true)
        case .replace(let value, let expected):
            let old = try existing(current, expected: expected)
            guard value.reference.object == old.reference.object, value.createdAt == old.createdAt,
                  !value.isDeleted, value.modifiedAt.value >= old.modifiedAt.value else { throw CollectionValidation.invalidMutation }
            guard value.protection == .ordinary else { throw CollectionValidation.unsupportedProtection }
            guard !value.title.utf8.elementsEqual(old.title.utf8) || value.members != old.members else {
                return .init(snapshot: old, changed: false)
            }
            guard value.reference.revision != expected else { throw CollectionValidation.invalidMutation }
            return .init(snapshot: value, changed: true)
        case .delete(let deletion):
            guard current?.reference.object == deletion.object else { throw CollectionValidation.invalidMutation }
            let old = try existing(current, expected: deletion.expectedRevision, active: false)
            if old.isDeleted { return .init(snapshot: old, changed: false) }
            guard deletion.object == old.reference.object, deletion.newRevision != deletion.expectedRevision,
                  deletion.modifiedAt.value >= old.modifiedAt.value else { throw CollectionValidation.invalidMutation }
            return try .init(snapshot: .init(reference: .init(object: deletion.object, revision: deletion.newRevision), title: old.title,
                createdAt: old.createdAt, modifiedAt: deletion.modifiedAt, protection: old.protection, isDeleted: true, members: old.members), changed: true)
        }
    }
    private static func existing(_ current: ManualCollectionSnapshot?, expected: ObjectRevision, active: Bool = true) throws -> ManualCollectionSnapshot {
        guard let current else { throw CollectionValidation.missingCollection }
        guard current.reference.revision == expected else { throw CollectionValidation.staleRevision }
        guard !active || !current.isDeleted else { throw CollectionValidation.deletedCollection }
        guard current.protection == .ordinary else { throw CollectionValidation.unsupportedProtection }
        return current
    }
}

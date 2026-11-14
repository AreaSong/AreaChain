import CoreContracts
import Domain

package enum ResourcePreparation {
    package static func apply(_ mutation: LocalResourceMutation, current: ResourceSnapshot?) throws -> (snapshot: ResourceSnapshot, changed: Bool) {
        switch mutation {
        case .create(let value):
            guard current == nil else { throw TaskPersistenceError.duplicateIdentity }
            guard value.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
            return (value, true)
        case .edit(let edit):
            guard let current else { throw TaskPersistenceError.missingObject }
            let old = current.metadata, proposed = edit.metadata
            guard old.protection == .ordinary, proposed.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
            guard proposed.reference.object == old.reference.object, proposed.createdAt == old.createdAt else {
                throw ResourceValidation.invalidMetadata
            }
            guard edit.expectedRevision == old.reference.revision else { throw DomainValidation.staleRevision }
            let sameText = old.name.utf8.elementsEqual(proposed.name.utf8) && old.notes.utf8.elementsEqual(proposed.notes.utf8)
            if sameText, edit.content == current.content { return (current, false) }
            guard proposed.reference.revision != old.reference.revision else { throw DomainValidation.unchangedRevision }
            if edit.content.reference == current.content.reference, edit.content != current.content { throw ResourceValidation.invalidVersion }
            return try (.init(metadata: proposed, content: edit.content), true)
        }
    }
}
extension LocalResourceMutation {
    package var target: ObjectRef {
        switch self {
        case .create(let value): value.metadata.reference.object
        case .edit(let value): value.metadata.reference.object
        }
    }
}

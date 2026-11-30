import CoreContracts
import Domain

package enum ResourcePreparation {
    package static func apply(_ mutation: LocalResourceMutation, current: ResourceSnapshot?) throws -> (snapshot: ResourceSnapshot, changed: Bool) {
        switch mutation {
        case .create(let value):
            guard current == nil else { throw TaskPersistenceError.duplicateIdentity }
            guard !value.metadata.isRecycled, value.metadata.lifecycleRevision == nil else { throw ResourceValidation.invalidMetadata }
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
            guard !old.isRecycled, !proposed.isRecycled, proposed.lifecycleRevision == old.lifecycleRevision else {
                throw ResourceValidation.unavailableLifecycle
            }
            let sameText = old.name.utf8.elementsEqual(proposed.name.utf8) && old.notes.utf8.elementsEqual(proposed.notes.utf8)
            if sameText, edit.content == current.content { return (current, false) }
            guard proposed.reference.revision != old.reference.revision else { throw DomainValidation.unchangedRevision }
            if edit.content.reference == current.content.reference, edit.content != current.content { throw ResourceValidation.invalidVersion }
            return try (.init(metadata: proposed, content: edit.content), true)
        case .setRecycled(let edit):
            guard let current else { throw TaskPersistenceError.missingObject }
            let old = current.metadata
            guard old.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
            guard old.reference == edit.expected else { throw DomainValidation.staleRevision }
            if old.isRecycled == edit.recycled { return (current, false) }
            guard edit.newRevision != old.reference.revision, edit.modifiedAt >= old.modifiedAt else { throw ResourceValidation.invalidMetadata }
            let metadata = try ResourceMetadata(reference: .init(object: old.reference.object, revision: edit.newRevision),
                name: old.name, notes: old.notes, createdAt: old.createdAt, modifiedAt: edit.modifiedAt,
                protection: old.protection, isRecycled: edit.recycled, lifecycleRevision: edit.newRevision)
            return try (.init(metadata: metadata, content: current.content), true)
        }
    }
}
extension LocalResourceMutation {
    package var target: ObjectRef {
        switch self {
        case .create(let value): value.metadata.reference.object
        case .edit(let value): value.metadata.reference.object
        case .setRecycled(let value): value.expected.object
        }
    }

    package var proposedContent: ResourceContentVersion? {
        switch self {
        case .create(let value): value.content
        case .edit(let value): value.content
        case .setRecycled: nil
        }
    }
}

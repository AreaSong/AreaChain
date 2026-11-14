import CoreContracts
import Domain
import Foundation

package struct PreparedRecordChange: Equatable, Sendable {
    package let snapshot: RecordAggregateSnapshot
    package let changed: Bool
}

package enum RecordAggregatePreparation {
    package static func validateContent(title: String?, document: ContentDocument) throws {
        guard title != nil || document.blocks.contains(where: { block in
            switch block.content {
            case .paragraph(let text), .heading(_, let text), .quote(let text), .listItem(_, let text), .code(_, let text):
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .reference, .table: return true
            }
        }) else { throw RecordValidation.emptyContent }
    }

    package static func apply(_ mutation: LocalRecordMutation, current: RecordAggregateSnapshot?) throws -> PreparedRecordChange {
        switch mutation {
        case .create(let value):
            guard current == nil else { throw TaskPersistenceError.duplicateIdentity }
            guard value.metadata.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
            return .init(snapshot: value, changed: true)
        case .edit(let edit):
            guard edit.metadata.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
            guard let current else { throw TaskPersistenceError.missingObject }
            let old = current.metadata
            guard old.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
            guard edit.reference == old.reference.object, edit.documentContext.owner == current.document.owner else {
                throw RecordValidation.invalidOwner
            }
            guard edit.expectedRevision == old.reference.revision else { throw DomainValidation.staleRevision }
            let document = try current.document.applying(edit.documentEdits, context: edit.documentContext)
            guard edit.metadata.createdAt == old.createdAt else { throw RecordValidation.invalidCreationTime }
            let proposed = edit.metadata
            let metadataChanged = !RecordMetadata.literalTitleEqual(old.title, proposed.title) || old.day != proposed.day ||
                old.protection != proposed.protection
            let bodyChanged: Bool
            if case .changed = document { bodyChanged = true } else { bodyChanged = false }
            guard metadataChanged || bodyChanged else { return .init(snapshot: current, changed: false) }
            guard edit.metadata.reference.revision != edit.expectedRevision else { throw DomainValidation.unchangedRevision }
            return try .init(snapshot: .init(metadata: proposed, document: document.document), changed: true)
        }
    }
}

extension LocalRecordMutation {
    package var target: ObjectRef {
        switch self {
        case .create(let value): value.metadata.reference.object
        case .edit(let value): value.reference
        }
    }
}

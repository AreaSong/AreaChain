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
            return try editing(edit.metadata, expected: edit.expectedRevision, owner: edit.documentContext.owner, current: current) {
                try $0.applying(edit.documentEdits, context: edit.documentContext)
            }
        case .contentHistory(let edit):
            return try editing(edit.metadata, expected: edit.expectedRevision, owner: edit.document.context.owner, current: current) {
                try $0.restoringHistory(from: edit.document.source, context: edit.document.context)
            }
        }
    }

    private static func editing(_ proposed: RecordMetadata, expected: ObjectRevision, owner: DocumentOwner,
                                current: RecordAggregateSnapshot?, document: (ContentDocument) throws -> DocumentMutation) throws -> PreparedRecordChange {
        guard proposed.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
        guard let current else { throw TaskPersistenceError.missingObject }
        let old = current.metadata
        guard old.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
        guard proposed.reference.object == old.reference.object, owner == current.document.owner else { throw RecordValidation.invalidOwner }
        guard expected == old.reference.revision else { throw DomainValidation.staleRevision }
        let document = try document(current.document)
        guard proposed.createdAt == old.createdAt else { throw RecordValidation.invalidCreationTime }
        let metadataChanged = !RecordMetadata.literalTitleEqual(old.title, proposed.title) || old.day != proposed.day || old.protection != proposed.protection
        guard metadataChanged || document.document != current.document else { return .init(snapshot: current, changed: false) }
        guard proposed.reference.revision != expected else { throw DomainValidation.unchangedRevision }
        return try .init(snapshot: .init(metadata: proposed, document: document.document), changed: true)
    }
}

extension LocalRecordMutation {
    package var target: ObjectRef {
        switch self {
        case .create(let value): value.metadata.reference.object
        case .edit(let value): value.reference
        case .contentHistory(let value): value.metadata.reference.object
        }
    }
}

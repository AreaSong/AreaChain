import CoreContracts
import Domain

package enum TaskDefinitionPreparation {
    package static func apply(_ edit: TaskDefinitionEdit, to current: TaskDefinitionContent) throws -> TaskDefinitionContent {
        guard current.definition.reference == edit.expected else { throw DomainValidation.staleRevision }
        let document: DocumentMutation
        if let restoring = edit.restoring {
            guard edit.documentEdits.isEmpty else { throw TaskAggregateError.invalidAggregate }
            document = try current.document.restoringHistory(from: restoring, context: edit.documentContext)
        } else {
            document = try current.document.applying(edit.documentEdits, context: edit.documentContext)
        }
        let definition = try replaceFields(current.definition, title: edit.title, priority: edit.priority, revision: edit.newRevision)
        return try .init(definition: definition, document: document.document)
    }

    package static func replaceFields(_ current: TaskDefinition, title: String?, priority: TaskPriority?, revision: ObjectRevision) throws
        -> TaskDefinition {
        let title = title ?? current.title, priority = priority ?? current.priority
        guard !current.title.utf8.elementsEqual(title.utf8) || current.priority != priority else { return current }
        guard revision != current.reference.revision else { throw DomainValidation.unchangedRevision }
        return try .init(reference: .init(object: current.reference.object, revision: revision), title: title, kind: current.kind,
            availability: current.availability, allowsSkipping: current.allowsSkipping, priority: priority, lifecycle: current.lifecycle)
    }
}

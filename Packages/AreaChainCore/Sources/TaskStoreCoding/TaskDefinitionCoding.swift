import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum TaskDefinitionCoding {
    package static func encode(_ request: TaskDefinitionRequest) throws -> Data {
        let object = request.edit.expected.object
        guard object.library == request.reference.library,
              request.edit.documentContext.owner == .init(object: object, kind: .taskDescription) else {
            throw TaskAggregateError.invalidAggregate
        }
        return try canonical(StoredDefinitionRequest(request))
    }

    package static func request(from data: Data) throws -> TaskDefinitionRequest {
        let value = try StoreCoding.decode(StoredDefinitionRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ content: TaskDefinitionContent) throws -> Data { try canonical(StoredDefinitionContent(content)) }

    package static func content(from data: Data) throws -> TaskDefinitionContent {
        let value = try StoreCoding.decode(StoredDefinitionContent.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredDefinitionContent: Codable {
    let definition: StoredDefinition
    let document: StoredDocument

    init(_ value: TaskDefinitionContent) {
        definition = .init(value.definition); document = .init(value.document)
    }

    func value() throws -> TaskDefinitionContent { try .init(definition: definition.value(), document: document.value()) }
}

private struct StoredDefinitionRequest: Codable {
    let format: Int
    let library: String
    let invocation: String
    let request: String
    let object: String
    let expectedDefinition: String
    let newDefinition: String
    let title: String?
    let priority: String?
    let expectedContent: String
    let newContent: String
    let edits: [StoredDocumentEdit]
    let restoring: StoredDocument?

    init(_ value: TaskDefinitionRequest) {
        let edit = value.edit
        format = 1
        library = value.reference.library.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
        object = edit.expected.object.object.rawValue.uuidString
        expectedDefinition = edit.expected.revision.rawValue.uuidString
        newDefinition = edit.newRevision.rawValue.uuidString
        title = edit.title; priority = edit.priority?.rawValue
        expectedContent = edit.documentContext.expectedRevision.rawValue.uuidString
        newContent = edit.documentContext.newRevision.rawValue.uuidString
        edits = edit.documentEdits.map(StoredDocumentEdit.init)
        restoring = edit.restoring.map(StoredDocument.init)
    }

    func value() throws -> TaskDefinitionRequest {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        let target = try StoreCoding.object(library: library, object: object)
        let ref = try CommitRequestRef(library: target.library, invocation: .init(validating: invocation), request: .init(validating: request))
        let parsed = priority.flatMap(TaskPriority.init(rawValue:))
        guard priority == nil || parsed != nil else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: ref, edit: .init(expected: .init(object: target, revision: .init(validating: expectedDefinition)),
            newRevision: .init(validating: newDefinition), title: title, priority: parsed,
            documentContext: .init(owner: .init(object: target, kind: .taskDescription),
                expectedRevision: .init(validating: expectedContent), newRevision: .init(validating: newContent)),
            documentEdits: edits.map { try $0.value() }, restoring: restoring?.value()))
    }
}

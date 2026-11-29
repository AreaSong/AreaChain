import ApplicationCore
import CoreContracts
import Domain

struct StoredDocumentHistory: Codable {
    let library: String
    let invocation: String
    let request: String
    let source: StoredDocument
    let ownerLibrary: String
    let owner: String
    let kind: String
    let expected: String
    let proposed: String

    init(_ value: DocumentHistoryEdit) {
        library = value.original.library.rawValue.uuidString; invocation = value.original.invocation.rawValue.uuidString
        request = value.original.request.rawValue.uuidString; source = .init(value.source)
        let context = value.context
        ownerLibrary = context.owner.object.library.rawValue.uuidString; owner = context.owner.object.object.rawValue.uuidString
        kind = context.owner.kind.rawValue; expected = context.expectedRevision.rawValue.uuidString
        proposed = context.newRevision.rawValue.uuidString
    }

    func value() throws -> DocumentHistoryEdit {
        guard let kind = DocumentOwner.Kind(rawValue: kind) else { throw TaskPersistenceError.corruptRecord }
        return try .init(original: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), source: source.value(),
            context: .init(owner: .init(object: StoreCoding.object(library: ownerLibrary, object: owner), kind: kind),
                expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), newRevision: .init(rawValue: StoreCoding.uuid(proposed))))
    }
}

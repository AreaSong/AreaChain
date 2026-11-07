import ApplicationCore
import CoreDataCandidate
import CoreContracts
import Domain
import Foundation
import LocalData

final class DocumentPersistenceLease: @unchecked Sendable {
    let tasks: any TaskPersistencePort
    let documents: any DocumentPersistencePort
    let close: () throws -> Void

    init(tasks: any TaskPersistencePort, documents: any DocumentPersistencePort, close: @escaping () throws -> Void) {
        self.tasks = tasks; self.documents = documents; self.close = close
    }
}

enum DocumentPersistenceExamples {
    static func rich(_ owner: DocumentOwner) throws -> ContentDocument {
        let text = "中文🙂\ne\u{301}\r\n\u{0}\t/task complete | > // =SUM(A1:A2)"
        let table = try DocumentExamples.table()
        let contents: [ContentBlock.Content] = [.paragraph(text), .heading(level: 2, text: text), .quote(text),
            .listItem(marker: .bullet, text: text), .listItem(marker: .numbered(4), text: text),
            .listItem(marker: .checklist(false), text: text), .code(language: nil, text: text),
            .code(language: "", text: text), .code(language: "swift", text: text), .table(table), .table(table)]
        var blocks = try contents.enumerated().map { try ContentBlock(id: DocumentExamples.block($0.offset), content: $0.element) }
        blocks.append(try DocumentExamples.reference(11, occurrence: 0, owner: owner.object))
        blocks.append(try DocumentExamples.reference(12, occurrence: 1,
            target: .fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision)), owner: owner.object))
        let relation = try RelationRef(id: DocumentExamples.relation(2), source: .init(owner: owner.object, position: .block(DocumentExamples.block(13))),
                                      target: .current(ContractExamples.task))
        blocks.append(try ContentBlock(id: DocumentExamples.block(13), content: .reference(kind: .object, relation: relation)))
        return try ContentDocument(owner: owner, revision: ContractExamples.revision, blocks: blocks)
    }

    static func open(_ engine: PersistenceEngine, root: URL) throws -> DocumentPersistenceLease {
        switch engine {
        case .grdb:
            let store = try TemporaryTaskStore(temporaryRoot: root, scope: DomainExamples.scope)
            return .init(tasks: store, documents: store, close: store.close)
        case .coreData:
            let store = try TemporaryCoreDataTaskStore(temporaryRoot: root, scope: DomainExamples.scope)
            return .init(tasks: store, documents: store, close: store.close)
        }
    }
}

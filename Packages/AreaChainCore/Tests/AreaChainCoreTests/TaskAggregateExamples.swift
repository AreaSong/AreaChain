import ApplicationCore
import CoreContracts
import Domain
import Foundation
import XCTest

enum TaskAggregateExamples {
    static func snapshot(_ index: Int = 0, title: String = "事项原文", body: String = "正文🙂\ne\u{301}") throws -> TaskAggregateSnapshot {
        let object = DomainExamples.numberedObject(index)
        let definition = try TaskDefinition(reference: .init(object: object, revision: DomainExamples.taskRevision), title: title, kind: .oneTime)
        return try .init(definition: definition,
            occurrence: TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID, revision: DomainExamples.initialRevision),
            document: ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: ContractExamples.revision,
                blocks: [DocumentExamples.paragraph(0, body)]))
    }

    static func request(_ mutation: LocalTaskMutation, reference: CommitRequestRef? = nil) -> LocalTaskRequest {
        .init(reference: reference ?? .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()), mutation: mutation)
    }

    static func edit(_ original: TaskAggregateSnapshot, title: String = "修改标题", body: String = "修改正文") -> LocalTaskMutation {
        .edit(.init(reference: original.occurrence.reference, title: title,
                    expectedDefinition: original.definition.reference.revision, newDefinition: .fresh(),
                    documentContext: .init(owner: original.document.owner, expectedRevision: original.document.revision, newRevision: .fresh()),
                    documentEdits: [.replaceText(DocumentExamples.block(0), body)]))
    }

    static func state(_ original: TaskAggregateSnapshot, command: OccurrenceCommand, time: Double = 500) throws -> LocalTaskMutation {
        try .state(.init(reference: original.occurrence.reference, command: command,
                         context: .init(expectedRevision: original.occurrence.revision, newRevision: .fresh()), fact: DomainExamples.fact(time)))
    }

    static func body(_ snapshot: TaskAggregateSnapshot) throws -> String {
        try snapshot.document.text(at: .init(owner: snapshot.document.owner.object, position: .block(DocumentExamples.block(0))))
    }

    static func output(_ outcome: CommitOutcome<TaskAggregateSnapshot>, file: StaticString = #filePath,
                       line: UInt = #line) throws -> TaskAggregateSnapshot {
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): return receipt.output
        case .noChange(let receipt): return receipt.output
        default: XCTFail("未获得明确提交结果", file: file, line: line); throw TaskPersistenceError.unavailable
        }
    }
}

import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 同一请求工厂供按钮和声明绑定后的命令调用；不复制领域状态转换或正文编辑规则。
enum CoreTaskRequests {
    static func mutation(_ operation: CoreTaskOperation, fields: [String: String],
                         item: TaskAggregateSnapshot?, library: LibraryID,
                         document: CoreDocumentSubmission? = nil, completion: CoreTaskPipelineCompletion? = nil) throws -> LocalTaskMutation {
        if operation == .create { return .create(try create(fields, library: library)) }
        guard let item else { throw CoreTaskFailure.invalidInput }
        if operation == .edit { return .edit(try edit(fields, item: item, document: document)) }
        if operation == .schedule {
            let patch = try CoreTaskTimingInput.patch(fields)
            guard patch != OccurrenceTimingPatch() else { throw CoreTaskFailure.invalidTiming }
            return .timing(.init(reference: item.occurrence.reference, patch: patch,
                context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh())))
        }
        guard operation == .complete || operation == .reopen else { throw CoreTaskFailure.invalidInput }
        let now = try completion?.time ?? Instant(Date())
        return .state(.init(reference: item.occurrence.reference, command: operation == .complete ? .complete : .reopen,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()),
            fact: .init(occurredAt: .known(now), recordedAt: now, source: .user), completionTarget: completion?.target))
    }

    private static func create(_ fields: [String: String], library: LibraryID) throws -> TaskAggregateSnapshot {
        guard let title = fields["title"] else { throw CoreTaskFailure.invalidInput }
        let object = ObjectRef(library: library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: title, kind: .oneTime)
        let timing = try CoreTaskTimingInput.patch(fields).applying(to: OccurrenceTiming())
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh(), timing: timing)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [try ContentBlock(id: .fresh(), content: .paragraph(fields["body"] ?? ""))])
        return try .init(definition: definition, occurrence: occurrence, document: document)
    }

    private static func edit(_ fields: [String: String], item: TaskAggregateSnapshot,
                             document: CoreDocumentSubmission?) throws -> TaskAggregateEdit {
        guard let title = fields["title"] else { throw CoreTaskFailure.invalidInput }
        let edits: [DocumentEdit]
        let context: DocumentEditContext
        if let document {
            guard document.baseline == item.document else { throw CoreTaskFailure.invalidInput }
            edits = document.edits; context = document.context
        } else {
            edits = try fields["body"].map { try CorePlainTextDocumentInput.edits($0, in: item.document) } ?? []
            context = .init(owner: item.document.owner, expectedRevision: item.document.revision, newRevision: .fresh())
        }
        return .init(reference: item.occurrence.reference, title: title,
            expectedDefinition: item.definition.reference.revision, newDefinition: .fresh(),
            documentContext: context,
            documentEdits: edits)
    }
}

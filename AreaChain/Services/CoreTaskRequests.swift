import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 同一请求工厂供按钮和声明绑定后的命令调用；不复制领域状态转换或正文编辑规则。
enum CoreTaskRequests {
    static func mutation(_ operation: CoreTaskOperation, fields: [String: String],
                         item: TaskAggregateSnapshot?, library: LibraryID) throws -> LocalTaskMutation {
        if operation == .create { return .create(try create(fields, library: library)) }
        guard let item else { throw CoreTaskFailure.invalidInput }
        if operation == .edit { return .edit(try edit(fields, item: item)) }
        guard operation == .complete || operation == .reopen else { throw CoreTaskFailure.invalidInput }
        let now = try Instant(Date())
        return .state(.init(reference: item.occurrence.reference, command: operation == .complete ? .complete : .reopen,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()),
            fact: .init(occurredAt: .known(now), recordedAt: now, source: .user)))
    }

    private static func create(_ fields: [String: String], library: LibraryID) throws -> TaskAggregateSnapshot {
        guard let title = fields["title"] else { throw CoreTaskFailure.invalidInput }
        let object = ObjectRef(library: library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: title, kind: .oneTime)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh())
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [try ContentBlock(id: .fresh(), content: .paragraph(fields["body"] ?? ""))])
        return try .init(definition: definition, occurrence: occurrence, document: document)
    }

    private static func edit(_ fields: [String: String], item: TaskAggregateSnapshot) throws -> TaskAggregateEdit {
        guard let title = fields["title"], let body = fields["body"] else { throw CoreTaskFailure.invalidInput }
        let edits: [DocumentEdit]
        if item.document.blocks.isEmpty {
            edits = [.insert(try ContentBlock(id: .fresh(), content: .paragraph(body)), before: nil)]
        } else if item.document.blocks.count == 1, let block = item.document.blocks.first, case .paragraph = block.content {
            edits = [.replaceText(block.id, body)]
        } else {
            // 此文本编辑入口不能扁平覆盖其它块、表格或引用。
            throw CoreTaskFailure.invalidInput
        }
        return .init(reference: item.occurrence.reference, title: title,
            expectedDefinition: item.definition.reference.revision, newDefinition: .fresh(),
            documentContext: .init(owner: item.document.owner, expectedRevision: item.document.revision, newRevision: .fresh()),
            documentEdits: edits)
    }
}

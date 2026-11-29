import CoreContracts
import Domain
import Foundation

/// 只保留已经冻结的追加批。目标元数据和历史恢复不可作为 OCR 输出。
public struct OCRTaskDescriptionAppend: Equatable, Sendable {
    package let request: TaskDefinitionRequest
    public var reference: CommitRequestRef { request.reference }
    public var target: ObjectRef { request.edit.expected.object }

    public func confirms(_ content: TaskDefinitionContent) -> Bool {
        let appended = request.edit.documentEdits.compactMap { edit -> ContentBlock? in
            if case .insert(let block, before: nil) = edit { return block }
            return nil
        }
        return content.definition.reference == request.edit.expected && content.definition.kind == .repeating &&
            content.document.owner == request.edit.documentContext.owner &&
            content.document.revision == request.edit.documentContext.newRevision &&
            !appended.isEmpty && appended.count == request.edit.documentEdits.count &&
            content.document.blocks.suffix(appended.count).elementsEqual(appended)
    }

    package init(request: TaskDefinitionRequest) throws {
        let edit = request.edit
        guard request.reference.library == edit.expected.object.library,
              edit.title == nil, edit.priority == nil, edit.restoring == nil,
              edit.documentContext.owner == .init(object: edit.expected.object, kind: .taskDescription) else {
            throw OCRValidation.invalidTarget
        }
        self.request = request
    }

    package func validate(against job: OCRJobSnapshot) throws {
        guard job.isComplete, reference.library == job.definition.reference.library else { throw OCRValidation.invalidTarget }
        var edits = request.edit.documentEdits.makeIterator()
        for page in job.pages {
            let heading = try Self.nextBlock(&edits)
            guard case .heading(level: 2, text: let title) = heading.content,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OCRValidation.invalidTarget }
            if let expected = page.text, !expected.isEmpty {
                let paragraph = try Self.nextBlock(&edits)
                guard case .paragraph(let text) = paragraph.content, text.utf8.elementsEqual(expected.utf8) else {
                    throw OCRValidation.invalidTarget
                }
            }
            let reference = try Self.nextBlock(&edits)
            guard case .reference(kind: .resource, relation: let relation) = reference.content,
                  relation.source == .init(owner: target, position: .block(reference.id)),
                  relation.target == .fixed(page.input.source) else { throw OCRValidation.invalidTarget }
        }
        guard edits.next() == nil else { throw OCRValidation.invalidTarget }
    }

    private static func nextBlock(_ edits: inout IndexingIterator<[DocumentEdit]>) throws -> ContentBlock {
        guard case .insert(let block, before: nil)? = edits.next() else { throw OCRValidation.invalidTarget }
        return block
    }
}

/// 只有原作业的耐久绑定能授权发布和核对。普通定义端口不消费该身份。
public protocol OCRTaskDescriptionOutputPort: Sendable {
    func commitOCRTaskDescription(job: OCRJobRef, request: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>
    func resolveOCRTaskDescription(job: OCRJobRef, request: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>?
}

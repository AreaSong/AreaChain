import CoreContracts
import Domain
import Foundation

/// 明确新建时一次准备完整请求；调用者持久关联后重试同payload，不重新生成块/关系身份。
public enum OCRRecordPreparation {
    public static func appendTaskDescription(job: OCRJobSnapshot, reference: CommitRequestRef, target: TaskDefinitionContent,
                                             newContentRevision: ContentRevision, sectionTitles: [String]) throws -> OCRTaskDescriptionAppend {
        let metadata = target.definition.reference, document = target.document
        guard job.definition.reference.library == reference.library, target.definition.kind == .repeating else {
            throw OCRValidation.invalidTarget
        }
        let edits = try appendEdits(job: job, owner: metadata.object, sectionTitles: sectionTitles)
        let request = TaskDefinitionRequest(reference: reference, edit: .init(expected: metadata, newRevision: metadata.revision,
            documentContext: .init(owner: document.owner, expectedRevision: document.revision, newRevision: newContentRevision),
            documentEdits: edits))
        return try .init(request: request)
    }

    public static func newRecord(job: OCRJobSnapshot, request: CommitRequestRef, metadata: RecordMetadata,
                                 documentRevision: ContentRevision, sectionTitles: [String]) throws -> LocalRecordRequest {
        guard request.library == job.definition.reference.library, metadata.reference.object.library == request.library else {
            throw OCRValidation.invalidTarget
        }
        guard metadata.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
        let owner = DocumentOwner(object: metadata.reference.object, kind: .record)
        let empty = try ContentDocument(owner: owner, revision: .fresh(), blocks: [])
        let edits = try appendEdits(job: job, owner: owner.object, sectionTitles: sectionTitles)
        let document = try empty.applying(edits, context: .init(owner: owner, expectedRevision: empty.revision, newRevision: documentRevision)).document
        return try .init(reference: request, mutation: .create(.init(metadata: metadata, document: document)))
    }

    /// 追加只返回共享DocumentEdit；旧aggregate双CAS与原请求仍由明确目标的调用方冻结并提交。
    public static func appendEdits(job: OCRJobSnapshot, owner: ObjectRef, sectionTitles: [String]) throws -> [DocumentEdit] {
        guard job.isComplete, owner.library == job.definition.reference.library, sectionTitles.count == job.pages.count,
              sectionTitles.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw OCRValidation.invalidTarget }
        var edits: [DocumentEdit] = []
        for (ordinal, page) in job.pages.enumerated() {
            edits.append(.insert(try .init(id: .fresh(), content: .heading(level: 2, text: sectionTitles[ordinal])), before: nil))
            if let text = page.text, !text.isEmpty { edits.append(.insert(try .init(id: .fresh(), content: .paragraph(text)), before: nil)) }
            let block = BodyBlockID.fresh()
            let relation = try RelationRef(id: .fresh(), source: .init(owner: owner, position: .block(block)), target: .fixed(page.input.source))
            edits.append(.insert(try .init(id: block, content: .reference(kind: .resource, relation: relation)), before: nil))
        }
        return edits
    }
}

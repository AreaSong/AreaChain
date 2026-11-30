import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreOCROutputOperation: String, CaseIterable {
    case newRecord = "ocr.new-record", appendRecord = "ocr.append-record", newTask = "ocr.new-task", appendTask = "ocr.append-task"
    case resolve = "ocr.output-resolve", retry = "ocr.output-retry"
    var command: String { String(rawValue.dropFirst(4)) }
    var chinese: String {
        switch self {
        case .newRecord: "新建记录"
        case .appendRecord: "追加记录"
        case .newTask: "新建事项"
        case .appendTask: "追加事项"
        case .resolve: "核对输出"
        case .retry: "重试输出"
        }
    }
}

@MainActor enum CoreOCRTargetPreparation {
    static func prepare(_ operation: CoreOCROutputOperation, job: OCRJobSnapshot, title: String?, task: TaskAggregateSnapshot?,
                        record: RecordAggregateSnapshot?, sectionTitles: [String],
                        taskDescription: TaskDefinitionContent? = nil) throws -> OCRTargetRequest {
        let library = job.definition.reference.library
        let request = CommitRequestRef(library: library, invocation: .fresh(), request: .fresh())
        switch operation {
        case .newRecord:
            let now = Date(), object = ObjectRef(library: library, object: .fresh())
            let instant = try Instant(now)
            let metadata = RecordMetadata(reference: .init(object: object, revision: .fresh()), title: title,
                day: try CoreRecordDates.day("", defaultAt: now, calendar: .current), createdAt: instant, modifiedAt: instant)
            return .record(try OCRRecordPreparation.newRecord(job: job, request: request, metadata: metadata,
                documentRevision: .fresh(), sectionTitles: sectionTitles))
        case .appendRecord:
            guard let record else { throw CoreOCRSessionError.invalidInput }
            let edits = try OCRRecordPreparation.appendEdits(job: job, owner: record.metadata.reference.object, sectionTitles: sectionTitles)
            let old = record.metadata
            let metadata = RecordMetadata(reference: .init(object: old.reference.object, revision: .fresh()), title: old.title,
                day: old.day, createdAt: old.createdAt, modifiedAt: try Instant(Date()), protection: old.protection)
            let mutation = LocalRecordMutation.edit(.init(metadata: metadata, expectedRevision: old.reference.revision,
                documentContext: .init(owner: record.document.owner, expectedRevision: record.document.revision, newRevision: .fresh()),
                documentEdits: edits))
            return .record(.init(reference: request, mutation: mutation))
        case .newTask:
            guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .create(let base) = try CoreTaskRequests.mutation(.create, fields: ["title": title], item: nil, library: library) else {
                throw CoreOCRSessionError.invalidInput
            }
            let edits = try OCRRecordPreparation.appendEdits(job: job, owner: base.definition.reference.object, sectionTitles: sectionTitles)
            let document = try base.document.applying(edits, context: .init(owner: base.document.owner,
                expectedRevision: base.document.revision, newRevision: .fresh())).document
            return .task(.init(reference: request, mutation: .create(try .init(definition: base.definition,
                occurrence: base.occurrence, document: document))))
        case .appendTask:
            if let taskDescription {
                return .taskDescription(try OCRRecordPreparation.appendTaskDescription(job: job, reference: request, target: taskDescription,
                    newContentRevision: .fresh(), sectionTitles: sectionTitles))
            }
            guard let task else { throw CoreOCRSessionError.invalidInput }
            let edits = try OCRRecordPreparation.appendEdits(job: job, owner: task.definition.reference.object, sectionTitles: sectionTitles)
            let mutation = LocalTaskMutation.edit(.init(reference: task.occurrence.reference, title: task.definition.title,
                expectedDefinition: task.definition.reference.revision, newDefinition: .fresh(),
                documentContext: .init(owner: task.document.owner, expectedRevision: task.document.revision, newRevision: .fresh()),
                documentEdits: edits))
            return .task(.init(reference: request, mutation: mutation, lifecycleRevision: task.definition.lifecycle?.revision))
        case .resolve, .retry: throw CoreOCRSessionError.invalidInput
        }
    }
}

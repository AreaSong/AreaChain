import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreOCROutputProjection: Identifiable {
    let binding: OCRTargetBinding
    var id: CommitRequestRef { binding.request.reference }
    var target: ObjectRef { binding.request.coreTargetObject }
    var requestLabel: String { id.invocation.rawValue.uuidString + "/" + id.request.rawValue.uuidString }
    var revisionLabel: String { binding.sourceRevision.rawValue.uuidString }
    var title: String? {
        switch binding.request {
        case .record(let request):
            switch request.mutation {
            case .create(let value): value.metadata.title
            case .edit(let value): value.metadata.title
            case .contentHistory, .setRecycled: nil
            }
        case .task(let request):
            switch request.mutation {
            case .create(let value): value.definition.title
            case .edit(let value): value.title
            case .state, .timing, .stateHistory, .descriptionHistory, .priority, .priorityHistory, .reminders, .remindersHistory, .scheduleHistory: nil
            }
        case .taskDescription: nil
        }
    }
    var operationKey: String {
        switch binding.request {
        case .record(let request):
            switch request.mutation {
            case .create: "ocr.action.new-record"
            case .edit: "ocr.action.append-record"
            case .contentHistory, .setRecycled: "ocr.output.unverified"
            }
        case .task(let request):
            switch request.mutation {
            case .create: "ocr.action.new-task"
            case .edit, .state: "ocr.action.append-task"
            case .timing, .stateHistory, .descriptionHistory, .priority, .priorityHistory, .reminders, .remindersHistory, .scheduleHistory:
                "ocr.output.unverified"
            }
        case .taskDescription: "ocr.action.append-task"
        }
    }
}

@MainActor @Observable final class CoreOCROutputDraft {
    let id = UUID()
    private(set) var generation = UUID()
    var title = "" { didSet { generation = UUID() } }
    var targetName = ""
}

struct CoreOCROutputInputSubmission {
    let job: OCRJobRef
    let id: UUID
    let generation: UUID
}

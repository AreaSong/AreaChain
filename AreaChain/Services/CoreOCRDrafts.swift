import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreOCRPageSelection: Equatable, Sendable {
    case all
    case explicit([Int])
}

struct CoreOCRDraftKey: Hashable { let job: OCRJobRef; let ordinal: Int }

@MainActor @Observable final class CoreOCRTextDraft {
    let id = UUID()
    private(set) var generation = UUID()
    private(set) var baseline: String
    private(set) var baselineRevision: ObjectRevision
    private var acknowledgedGeneration = UUID()
    var hasUnacknowledgedInput: Bool { generation != acknowledgedGeneration }
    var text: String { didSet { generation = UUID() } }
    init(_ text: String, revision: ObjectRevision) {
        baseline = text; self.text = text; baselineRevision = revision; acknowledgedGeneration = generation
    }
    var isDirty: Bool { !text.utf8.elementsEqual(baseline.utf8) }
    func acknowledge(_ saved: String, generation: UUID, revision: ObjectRevision) {
        baseline = saved; baselineRevision = revision
        if self.generation == generation { text = saved; acknowledgedGeneration = self.generation }
    }
}

enum CoreOCROrigin {
    case progress
    case correction(CoreOCRDraftKey, id: UUID, generation: UUID)
}

struct CoreOCRPending {
    let request: LocalOCRRequest
    let origin: CoreOCROrigin
    let sourcePage: OCRInputPage
    let command: CoreCommandSubmission?
}

enum CoreOCRSessionError: Error { case busy, invalidInput, pending, rejected, dirtyDraft }

enum CoreOCRPhase { case idle, preparing, recognizing, committing, reading }

struct CoreOCRListSource: Equatable {
    let source: ContentVersionRef
    let generation: UUID
    let cursor: InvocationID?
}

struct CoreOCRSelectionSource: Equatable {
    let job: OCRJobRef
    let ordinal: Int
    let generation: UUID
}

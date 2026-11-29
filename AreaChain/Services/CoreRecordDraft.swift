import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreRecordDraftGeneration: Equatable {
    let fields: UUID
    let body: UUID
}

@MainActor @Observable
final class CoreRecordCreateDraft {
    let id = UUID()
    private var fieldGeneration = UUID()
    var title = "" { didSet { fieldGeneration = UUID() } }
    var dayText = "" { didSet { fieldGeneration = UUID() } }
    let document: CoreDocumentEditorSession

    init(library: LibraryID) throws {
        document = CoreDocumentEditorSession(try ContentDocument(owner: .init(
            object: .init(library: library, object: .fresh()), kind: .record), revision: .fresh(), blocks: []))
    }

    var generation: CoreRecordDraftGeneration { .init(fields: fieldGeneration, body: document.editGeneration) }

    var isDirty: Bool { !title.isEmpty || !dayText.isEmpty || document.isDirty }
}

@MainActor @Observable
final class CoreRecordEditDraft {
    let id = UUID()
    private(set) var baseline: RecordAggregateSnapshot
    private var fieldGeneration = UUID()
    var title: String { didSet { fieldGeneration = UUID() } }
    var dayText: String { didSet { fieldGeneration = UUID() } }
    let document: CoreDocumentEditorSession

    init(_ value: RecordAggregateSnapshot, document existing: CoreDocumentEditorSession? = nil) throws {
        if let existing, existing.baseline != value.document { throw CoreDocumentEditorError.mismatchedSubmission }
        baseline = value; title = value.metadata.title ?? ""; dayText = CoreRecordDates.key(value.metadata.day)
        document = existing ?? CoreDocumentEditorSession(value.document)
    }

    var generation: CoreRecordDraftGeneration { .init(fields: fieldGeneration, body: document.editGeneration) }

    var isDirty: Bool {
        !title.utf8.elementsEqual((baseline.metadata.title ?? "").utf8) ||
            dayText != CoreRecordDates.key(baseline.metadata.day) || document.isDirty
    }

    func acknowledge(_ value: RecordAggregateSnapshot, submission: CoreDocumentSubmission) throws {
        try document.acknowledge(submission, saved: value.document)
        baseline = value
    }
}

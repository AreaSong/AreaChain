import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable
final class CoreRecordCreateDraft {
    let id = UUID()
    var title = ""
    var dayText = ""
    let document: CoreDocumentEditorSession

    init(library: LibraryID) throws {
        document = CoreDocumentEditorSession(try ContentDocument(owner: .init(
            object: .init(library: library, object: .fresh()), kind: .record), revision: .fresh(), blocks: []))
    }

    var isDirty: Bool { !title.isEmpty || !dayText.isEmpty || document.isDirty }
}

@MainActor @Observable
final class CoreRecordEditDraft {
    let id = UUID()
    private(set) var baseline: RecordAggregateSnapshot
    var title: String
    var dayText: String
    let document: CoreDocumentEditorSession

    init(_ value: RecordAggregateSnapshot, document existing: CoreDocumentEditorSession? = nil) throws {
        if let existing, existing.baseline != value.document { throw CoreDocumentEditorError.mismatchedSubmission }
        baseline = value; title = value.metadata.title ?? ""; dayText = CoreRecordDates.key(value.metadata.day)
        document = existing ?? CoreDocumentEditorSession(value.document)
    }

    var isDirty: Bool {
        !title.utf8.elementsEqual((baseline.metadata.title ?? "").utf8) ||
            dayText != CoreRecordDates.key(baseline.metadata.day) || document.isDirty
    }

    func acknowledge(_ value: RecordAggregateSnapshot, submission: CoreDocumentSubmission) throws {
        try document.acknowledge(submission, saved: value.document)
        baseline = value
    }
}

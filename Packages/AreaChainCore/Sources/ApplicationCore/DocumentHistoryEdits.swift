import CoreContracts
import Domain

public struct DocumentHistoryEdit: Equatable, Sendable {
    public let original: CommitRequestRef
    public let source: ContentDocument
    public let context: DocumentEditContext

    package init(original: CommitRequestRef, source: ContentDocument, context: DocumentEditContext) {
        self.original = original; self.source = source; self.context = context
    }
}

public struct TaskDescriptionHistoryEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let expectedDefinition: ObjectRevision
    public let newDefinition: ObjectRevision
    public let title: String
    public let document: DocumentHistoryEdit

    package init(reference: OccurrenceRef, expectedDefinition: ObjectRevision, newDefinition: ObjectRevision, title: String,
                 document: DocumentHistoryEdit) {
        self.reference = reference; self.expectedDefinition = expectedDefinition; self.newDefinition = newDefinition
        self.title = title; self.document = document
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.expectedDefinition == rhs.expectedDefinition && lhs.newDefinition == rhs.newDefinition &&
            lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.document == rhs.document
    }
}

public struct RecordContentHistoryEdit: Equatable, Sendable {
    public let metadata: RecordMetadata
    public let expectedRevision: ObjectRevision
    public let document: DocumentHistoryEdit

    package init(metadata: RecordMetadata, expectedRevision: ObjectRevision, document: DocumentHistoryEdit) {
        self.metadata = metadata; self.expectedRevision = expectedRevision; self.document = document
    }
}

extension LocalTaskMutation {
    package var isHistoryEdit: Bool {
        switch self {
        case .stateHistory, .descriptionHistory, .priorityHistory, .remindersHistory, .scheduleHistory: true
        case .create, .edit, .state, .timing, .priority, .reminders: false
        }
    }
}

extension LocalRecordMutation {
    package var isHistoryEdit: Bool {
        switch self {
        case .contentHistory: true
        case .create, .edit, .setRecycled: false
        }
    }

    public var acceptsOCRTargetBinding: Bool {
        switch self {
        case .create, .edit: true
        case .contentHistory, .setRecycled: false
        }
    }
}

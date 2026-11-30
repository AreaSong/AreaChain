import CoreContracts
import Domain

/// 共有内容的修订与任何一次执行独立。
public struct TaskDefinitionContent: Equatable, Sendable {
    public let definition: TaskDefinition
    public let document: ContentDocument

    public init(definition: TaskDefinition, document: ContentDocument) throws {
        guard document.owner == DocumentOwner(object: definition.reference.object, kind: .taskDescription) else {
            throw TaskAggregateError.invalidAggregate
        }
        self.definition = definition
        self.document = document
    }

    package init(_ aggregate: TaskAggregateSnapshot) {
        definition = aggregate.definition
        document = aggregate.document
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.definition == rhs.definition && lhs.definition.title.utf8.elementsEqual(rhs.definition.title.utf8)
            && lhs.document == rhs.document
    }

    public func applying(_ edit: TaskDefinitionEdit) throws -> TaskDefinitionContent {
        try TaskDefinitionPreparation.apply(edit, to: self)
    }
}

public struct TaskDefinitionEdit: Equatable, Sendable {
    public let expected: ObjectRevisionRef
    public let newRevision: ObjectRevision
    public let title: String?
    public let priority: TaskPriority?
    public let documentContext: DocumentEditContext
    public let documentEdits: [DocumentEdit]
    package let restoring: ContentDocument?

    public init(expected: ObjectRevisionRef, newRevision: ObjectRevision, title: String? = nil, priority: TaskPriority? = nil,
                documentContext: DocumentEditContext, documentEdits: [DocumentEdit] = []) {
        self.init(expected: expected, newRevision: newRevision, title: title, priority: priority,
            documentContext: documentContext, documentEdits: documentEdits, restoring: nil)
    }

    package init(expected: ObjectRevisionRef, newRevision: ObjectRevision, title: String?, priority: TaskPriority?,
                 documentContext: DocumentEditContext, documentEdits: [DocumentEdit], restoring: ContentDocument?) {
        self.expected = expected; self.newRevision = newRevision; self.title = title; self.priority = priority
        self.documentContext = documentContext; self.documentEdits = documentEdits; self.restoring = restoring
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.expected == rhs.expected && lhs.newRevision == rhs.newRevision && RecordMetadata.literalTitleEqual(lhs.title, rhs.title)
            && lhs.priority == rhs.priority && lhs.documentContext == rhs.documentContext && lhs.documentEdits == rhs.documentEdits
            && lhs.restoring == rhs.restoring
    }
}

public struct TaskDefinitionRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let edit: TaskDefinitionEdit

    public init(reference: CommitRequestRef, edit: TaskDefinitionEdit) {
        self.reference = reference
        self.edit = edit
    }
}

public struct TaskDefinitionCursor: Equatable, Sendable {
    package let after: ObjectRef
    package let stamp: ListReadStamp

    package let recycled: Bool

    package init(after: ObjectRef, stamp: ListReadStamp, recycled: Bool = false) {
        self.after = after; self.stamp = stamp; self.recycled = recycled
    }
}

public struct TaskDefinitionPage: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public let definition: TaskDefinition
        public let content: ContentVersionRef

        package init(definition: TaskDefinition, content: ContentVersionRef) {
            self.definition = definition
            self.content = content
        }
    }

    public let items: [Candidate]
    public let next: TaskDefinitionCursor?

    package init(items: [Candidate], next: TaskDefinitionCursor?) { self.items = items; self.next = next }
}

public protocol TaskDefinitionContentPort: Sendable {
    func readTaskDefinitionContent(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent
    func listTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage
    func commitTaskDefinition(_ request: TaskDefinitionRequest) throws -> CommitOutcome<TaskDefinitionContent>
    func resolveTaskDefinition(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>?
}

import CoreContracts
import Domain

public struct TaskCaptureTagDraft: Equatable, Sendable {
    public let name: String
    public let candidate: ObjectRevisionRef
    public let createRequest: CommitRequestID
    public let linkRequest: CommitRequestID
    public let relation: RelationID
    public let relationRevision: ObjectRevision

    public init(
        name: String, candidate: ObjectRevisionRef, createRequest: CommitRequestID,
        linkRequest: CommitRequestID, relation: RelationID, relationRevision: ObjectRevision
    ) {
        self.name = name
        self.candidate = candidate
        self.createRequest = createRequest
        self.linkRequest = linkRequest
        self.relation = relation
        self.relationRevision = relationRevision
    }

    public init(name: String, library: LibraryID) {
        self.init(name: name, candidate: .init(object: .init(library: library, object: .fresh()), revision: .fresh()),
                  createRequest: .fresh(), linkRequest: .fresh(), relation: .fresh(), relationRevision: .fresh())
    }
}

public struct LocalTaskCaptureRequest: Equatable, Sendable {
    /// 每次捕获的原始名称数预算，含重复项及其固定请求身份。
    public static let maximumTagDrafts = 64

    package enum Validation: Error { case tooManyTagDrafts, duplicateIdentity }

    public let reference: CommitRequestRef
    public let task: TaskAggregateSnapshot
    public let taskRequest: CommitRequestID
    public let tags: [TaskCaptureTagDraft]

    public init(reference: CommitRequestRef, task: TaskAggregateSnapshot, taskRequest: CommitRequestID, tags: [TaskCaptureTagDraft]) {
        self.reference = reference
        self.task = task
        self.taskRequest = taskRequest
        self.tags = tags
    }

    public init(reference: CommitRequestRef, task: TaskAggregateSnapshot, tagNames: [String]) {
        self.init(reference: reference, task: task, taskRequest: .fresh(),
                  tags: tagNames.map { .init(name: $0, library: reference.library) })
    }

    package func child(_ id: CommitRequestID) -> CommitRequestRef {
        .init(library: reference.library, invocation: reference.invocation, request: id)
    }

    package var taskCreation: LocalTaskRequest { .init(reference: child(taskRequest), mutation: .create(task)) }
    package var childIDs: [CommitRequestID] { [taskRequest] + tags.flatMap { [$0.createRequest, $0.linkRequest] } }
    package var member: TagMemberRef { .init(object: task.definition.reference.object, kind: .task) }

    package func effectiveTags() throws -> [TaskCaptureTagDraft] {
        guard tags.count <= Self.maximumTagDrafts else { throw Validation.tooManyTagDrafts }
        let identities = childIDs
        guard Set(identities + [reference.request]).count == identities.count + 1,
              Set(tags.map(\.candidate.object) + [member.object]).count == tags.count + 1,
              Set(tags.map(\.relation)).count == tags.count else { throw Validation.duplicateIdentity }
        let scope = LibraryScope(library: reference.library)
        try scope.validate(member.object)
        var keys = Set<String>()
        return try tags.filter { draft in
            try scope.validate(draft.candidate.object)
            let candidate = try LibraryTag(reference: draft.candidate, name: draft.name)
            return keys.insert(candidate.key).inserted
        }
    }

    package func attachment(_ draft: TaskCaptureTagDraft, tag: LibraryTag) -> LocalTagRequest {
        let proposed = TagMembership(tag: tag.reference.object, member: member, id: draft.relation,
                                     revision: draft.relationRevision, isLinked: true)
        return .init(reference: child(draft.linkRequest), mutation: .membership(.init(tag: tag.reference, expectedRevision: nil, proposed: proposed)))
    }
}

public struct TaskCaptureTagResult: Equatable, Sendable {
    public let creation: CommitReceipt<TagStoredValue>?
    public let attachment: CommitReceipt<TagStoredValue>

    public init(creation: CommitReceipt<TagStoredValue>?, attachment: CommitReceipt<TagStoredValue>) {
        self.creation = creation
        self.attachment = attachment
    }
}

public struct TaskCaptureResult: Equatable, Sendable {
    public let task: CommitReceipt<TaskAggregateSnapshot>
    public let tags: [TaskCaptureTagResult]

    public init(task: CommitReceipt<TaskAggregateSnapshot>, tags: [TaskCaptureTagResult]) {
        self.task = task
        self.tags = tags
    }
}

public protocol TaskCapturePersistencePort: Sendable {
    func commitTaskCapture(_ request: LocalTaskCaptureRequest) throws -> CommitOutcome<TaskCaptureResult>
    func resolveTaskCapture(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskCaptureResult>?
}

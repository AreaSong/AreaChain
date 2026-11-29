import CoreContracts
import Domain

/// 只保存原始目标写入请求，不执行默认目标组织，也不授予写入资格。
public enum OCRTargetRequest: Equatable, Sendable {
    case task(LocalTaskRequest)
    case record(LocalRecordRequest)
    case taskDescription(OCRTaskDescriptionAppend)
}
public struct OCRTargetBinding: Equatable, Sendable {
    public let sourceRevision: ObjectRevision
    public let request: OCRTargetRequest
    public init(sourceRevision: ObjectRevision, request: OCRTargetRequest) { self.sourceRevision = sourceRevision; self.request = request }
}
public struct OCRJobSnapshot: Equatable, Sendable {
    public let definition: OCRJobDefinition
    public let revision: ObjectRevision
    public let pages: [OCRPageSnapshot]
    public let isStopped: Bool
    public let bindings: [OCRTargetBinding]
    public init(definition: OCRJobDefinition, revision: ObjectRevision, pages: [OCRPageSnapshot],
                isStopped: Bool = false, bindings: [OCRTargetBinding] = []) throws {
        try OCRPreparation.validate(definition: definition, pages: pages, stopped: isStopped, bindings: bindings)
        self.definition = definition; self.revision = revision; self.pages = pages; self.isStopped = isStopped; self.bindings = bindings
    }
    public var nextOrdinal: Int? { pages.firstIndex { $0.result?.isSuccess != true } }
    public var isComplete: Bool { nextOrdinal == nil }
}
public enum OCRJobEdit: Equatable, Sendable {
    case recordPage(ordinal: Int, result: OCRPageResult)
    case revisePage(ordinal: Int, text: String)
    case resume
    case bindTarget(OCRTargetRequest)
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.recordPage(let a, let left), .recordPage(let b, let right)): a == b && left == right
        case (.revisePage(let a, let left), .revisePage(let b, let right)): a == b && left.utf8.elementsEqual(right.utf8)
        case (.resume, .resume): true
        case (.bindTarget(let left), .bindTarget(let right)): left == right
        default: false
        }
    }
}
public struct OCRJobMutation: Equatable, Sendable {
    public let reference: OCRJobRef
    public let expectedRevision: ObjectRevision
    public let newRevision: ObjectRevision
    public let edit: OCRJobEdit
    public init(reference: OCRJobRef, expectedRevision: ObjectRevision, newRevision: ObjectRevision, edit: OCRJobEdit) {
        self.reference = reference; self.expectedRevision = expectedRevision; self.newRevision = newRevision; self.edit = edit
    }
}
public enum LocalOCRMutation: Equatable, Sendable { case create(OCRJobDefinition, revision: ObjectRevision), edit(OCRJobMutation) }
public struct LocalOCRRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: LocalOCRMutation
    public init(reference: CommitRequestRef, mutation: LocalOCRMutation) { self.reference = reference; self.mutation = mutation }
}
public struct OCRJobPage: Equatable, Sendable {
    public let items: [OCRJobSnapshot]
    public let next: InvocationID?
    public init(items: [OCRJobSnapshot], next: InvocationID?) { self.items = items; self.next = next }
}
public protocol OCRPersistencePort: Sendable {
    func readOCRJob(_ reference: OCRJobRef) throws -> OCRJobSnapshot?
    func listOCRJobs(source: ContentVersionRef, limit: Int, after: InvocationID?) throws -> OCRJobPage
    func commitOCR(_ request: LocalOCRRequest) throws -> CommitOutcome<OCRJobSnapshot>
    func resolveOCR(_ reference: CommitRequestRef) throws -> CommitOutcome<OCRJobSnapshot>?
}

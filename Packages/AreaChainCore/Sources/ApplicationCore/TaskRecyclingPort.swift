import CoreContracts
import Domain

/// 时间随原请求冻结，恢复必须针对所见墓碑。
public struct TaskLifecycleRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let expected: ObjectRevisionRef
    public let revision: ObjectRevision
    public let recycled: Bool
    public let effectiveAt: Instant

    public init(reference: CommitRequestRef, expected: ObjectRevisionRef, revision: ObjectRevision,
                recycled: Bool, effectiveAt: Instant) {
        self.reference = reference
        self.expected = expected
        self.revision = revision
        self.recycled = recycled
        self.effectiveAt = effectiveAt
    }

    public func accepts(_ output: TaskDefinitionContent, from baseline: TaskDefinitionContent) -> Bool {
        (try? applying(to: baseline)) == output
    }

    package func applying(to current: TaskDefinitionContent) throws -> TaskDefinitionContent {
        let before = current.definition
        guard expected == before.reference, revision != expected.revision, recycled != before.isRecycled,
              before.lifecycle.map({ effectiveAt >= $0.effectiveAt }) ?? true else { throw DomainValidation.staleRevision }
        let definition = try TaskDefinition(reference: .init(object: expected.object, revision: revision), title: before.title,
            kind: before.kind, availability: before.availability, allowsSkipping: before.allowsSkipping, priority: before.priority,
            lifecycle: .init(revision: revision, isRecycled: recycled, effectiveAt: effectiveAt))
        return try .init(definition: definition, document: current.document)
    }
}

public protocol TaskRecyclingPort: Sendable {
    func readRecycledTaskDefinition(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent
    func listRecycledTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage
    func inspectRecycledTaskDefinition(_ expected: ObjectRevisionRef) throws -> TaskDefinitionContent
    func commitTaskLifecycle(_ request: TaskLifecycleRequest) throws -> CommitOutcome<TaskDefinitionContent>
    func resolveTaskLifecycle(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>?
}

import CoreContracts
import Domain
import Foundation

/// 当前可持久化的工作台动作契约。App 注册和耐久计划使用同一声明。
public enum PipelineCompletionContract {
    public static let legacyQuery = CommandRegistration(contract: .init(id: "search.query", version: 2), syntax: .init(
        paths: [["search", "query"], ["搜索", "查询"]], parameters: [.init(key: "text", type: .text, required: true, positional: true)],
        input: .none, output: .contentSearch))
    public static let query = CommandRegistration(contract: .init(id: "search.query", version: 3), syntax: .init(
        paths: legacyQuery.syntax.paths,
        parameters: [.init(key: "text", type: .text, positional: true), .init(key: "types", type: .text), .init(key: "tags", type: .text)],
        input: .none, output: .contentSearch))
    public static let tasks = CommandRegistration(contract: .init(id: "search.tasks", version: 1), syntax: .init(
        paths: [["search", "tasks"], ["搜索", "筛选事项"]], parameters: [], input: .contentSearch, output: .taskSearchMatches,
        pipelineInput: .required))
    public static let complete = CommandRegistration(contract: .init(id: "task.complete", version: 2), syntax: .init(
        paths: [["task", "complete"], ["事项", "完成"]], parameters: [.init(key: "target", type: .target, required: true, positional: true)],
        input: .taskSearchMatches, output: .none, pipelineInput: .insteadOfParameter("target")))
    public static let registrations = [query, tasks, complete]
    public static let legacyRegistrations = [legacyQuery, tasks, complete]
}

/// 原输入与类型化参数只在普通合成库中保存。它们不进入诊断，不提供访问资格。
public struct PipelineRunIntent: Equatable, Sendable {
    public let id: InvocationID
    public let source: String
    public let steps: [BoundCommandStep]
    public let query: ContentSearchRequest
    public let submittedAt: Instant
    public let tagBindings: [ObjectRef]

    public init(id: InvocationID, source: String, steps: [BoundCommandStep], query: ContentSearchRequest, submittedAt: Instant,
                tagBindings: [ObjectRef] = []) {
        self.id = id; self.source = source; self.steps = steps; self.query = query; self.submittedAt = submittedAt
        self.tagBindings = tagBindings
    }

    public var registrations: [CommandRegistration] { steps.map(\.registration) }
    package var usesCurrentQuery: Bool { registrations.first == PipelineCompletionContract.query }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.source.utf8.elementsEqual(rhs.source.utf8) && lhs.steps == rhs.steps &&
            lhs.query == rhs.query && lhs.submittedAt == rhs.submittedAt && lhs.tagBindings == rhs.tagBindings
    }
}

public enum PipelineRunPhase: String, Equatable, Sendable { case waiting, paused, cancelled, completed, rejected }

public struct PipelineRunVersion: Equatable, Sendable {
    public let id: InvocationID
    public let revision: Int64
    public init(id: InvocationID, revision: Int64) { self.id = id; self.revision = revision }
}

package struct PipelineTagWitness: Equatable, Sendable {
    package let tag: ObjectRef
    package let relation: RelationID
    package let edgeRevision: ObjectRevision
    package let lifecycleRevision: ObjectRevision?
    package init(tag: ObjectRef, relation: RelationID, edgeRevision: ObjectRevision, lifecycleRevision: ObjectRevision?) {
        self.tag = tag; self.relation = relation; self.edgeRevision = edgeRevision; self.lifecycleRevision = lifecycleRevision
    }
}

package struct PipelineSearchWitness: Equatable, Sendable {
    package let version: PipelineRunVersion
    package let tags: [PipelineTagWitness]
    package let connection: UUID?
    package init(version: PipelineRunVersion, tags: [PipelineTagWitness], connection: UUID? = nil) {
        self.version = version; self.tags = tags; self.connection = connection
    }
    package static func == (lhs: Self, rhs: Self) -> Bool {
        // 连接只用于首次封存。回读按持久语义与当次结果比较。
        lhs.version == rhs.version && lhs.tags == rhs.tags
    }
}

public struct PipelineRunSummary: Equatable, Sendable, Identifiable {
    public let library: LibraryID
    public let version: PipelineRunVersion
    public let ordinal: Int64
    public let phase: PipelineRunPhase
    public let completedSteps: Int
    public let submittedAt: Instant
    public let source: String
    public var id: InvocationID { version.id }

    package init(library: LibraryID, version: PipelineRunVersion, ordinal: Int64, phase: PipelineRunPhase,
                 completedSteps: Int, submittedAt: Instant, source: String) {
        self.library = library; self.version = version; self.ordinal = ordinal; self.phase = phase
        self.completedSteps = completedSteps; self.submittedAt = submittedAt; self.source = source
    }
}

public struct PipelineRunSnapshot: Equatable, Sendable {
    public let intent: PipelineRunIntent
    public let ordinal: Int64
    public let version: PipelineRunVersion
    public let phase: PipelineRunPhase
    public let search: ContentSearchSnapshot?
    public let tasks: [ContentSearchHit]?
    public let prepared: LocalTaskRequest?
    public let result: CommitOutcome<TaskAggregateSnapshot>?

    public var summary: PipelineRunSummary {
        .init(library: intent.query.query.library, version: version, ordinal: ordinal, phase: phase,
            completedSteps: phase == .completed ? intent.steps.count : tasks != nil ? 2 : search != nil ? 1 : 0,
            submittedAt: intent.submittedAt, source: String(intent.source.prefix(160)))
    }

    package init(intent: PipelineRunIntent, ordinal: Int64, revision: Int64, phase: PipelineRunPhase, search: ContentSearchSnapshot?,
                 tasks: [ContentSearchHit]?, prepared: LocalTaskRequest?, result: CommitOutcome<TaskAggregateSnapshot>?) {
        self.intent = intent; self.ordinal = ordinal; version = .init(id: intent.id, revision: revision); self.phase = phase
        self.search = search; self.tasks = tasks; self.prepared = prepared; self.result = result
    }
}

public enum PipelineRunUpdate: Sendable {
    case search(ContentSearchSnapshot), tasks([ContentSearchHit]), prepare, commit, pause, resume, cancel
}

public enum PipelineRunWrite: Equatable, Sendable {
    case confirmed(PipelineRunSnapshot)
    case unknown
}

public enum PipelineRunError: Error, Equatable, Sendable {
    case unsupportedPlan, mismatchedIntent, staleVersion, invalidTransition, invalidOutput, staleTarget, unavailableTag
}

/// 单库运行及结果。只读查询永远不推进阶段。
public protocol PipelineRunPersistencePort: Sendable {
    func beginPipelineRun(_ intent: PipelineRunIntent) throws -> PipelineRunWrite
    func readPipelineRun(_ id: InvocationID) throws -> PipelineRunSnapshot?
    func listPipelineRuns(limit: Int, before: Int64?) throws -> [PipelineRunSummary]
    func updatePipelineRun(_ version: PipelineRunVersion, _ update: PipelineRunUpdate) throws -> PipelineRunWrite
    func readPipelineSearch(_ version: PipelineRunVersion, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot
}

extension PipelineRunPersistencePort {
    public func readPipelineSearch(_ version: PipelineRunVersion, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        throw PipelineRunError.unsupportedPlan
    }
}

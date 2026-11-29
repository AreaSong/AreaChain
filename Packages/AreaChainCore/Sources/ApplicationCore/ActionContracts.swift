import CoreContracts
import Domain

public struct ActionContract: Hashable, Sendable, Codable {
    public let id: String
    public let version: UInt

    public init(id: String, version: UInt) {
        self.id = id
        self.version = version
    }
}

public struct ActionDefinition: Equatable, Sendable {
    public enum TargetCardinality: Equatable, Sendable { case one, oneOrMore }
    public enum Effect: Equatable, Sendable { case completeSelectedOccurrences, completeFrozenGroup }
    public enum Recovery: Equatable, Sendable { case conflictCheckedUndoNotImplemented }

    public let contract: ActionContract
    public let titleKey: String
    public let targetCardinality: TargetCardinality
    public let effect: Effect
    public let recovery: Recovery
    public let command: CommandDeclaration
}

/// 声明只描述准备契约；不能借符合协议绕过未来统一提交与访问边界。
public protocol ActionSpec {
    associatedtype Input: Equatable & Sendable
    associatedtype Plan: Equatable & Sendable
    static var definition: ActionDefinition { get }
}

public enum CompleteOccurrencesAction: ActionSpec {
    public typealias Input = CompleteOccurrencesInput
    public typealias Plan = PreparedOccurrenceCompletion
    public static let definition = ActionDefinition(contract: .init(id: "task.occurrence.complete", version: 1),
        titleKey: "action.task.occurrence.complete", targetCardinality: .oneOrMore,
        effect: .completeSelectedOccurrences, recovery: .conflictCheckedUndoNotImplemented,
        command: CompletionCommandDeclarations.ordinary)
}

public enum CompleteGroupAction: ActionSpec {
    public typealias Input = CompleteGroupInput
    public typealias Plan = PreparedGroupCompletion
    public static let definition = ActionDefinition(contract: .init(id: "task.occurrence.completeGroup", version: 1),
        titleKey: "action.task.occurrence.completeGroup", targetCardinality: .one,
        effect: .completeFrozenGroup, recovery: .conflictCheckedUndoNotImplemented,
        command: CompletionCommandDeclarations.group)
}

public enum PreparationIssue: Error, Equatable, Sendable {
    case unknownAction(String)
    case unsupportedVersion(ActionContract, supported: UInt)
    case inputActionMismatch(expected: ActionContract, actual: ActionContract)
    case selection(TaskTargetSelectionError)
    case scope(ContractViolation)
    case hierarchy(GroupCompletionError)
    case structure(HierarchyValidation)
    case domain(DomainValidation)
    case insufficientCoverage(MembershipCoverage)
    case selectionScopeMismatch
    case definitionCandidatesMismatch(ObjectRef)
    case staleMembership
    case staleTarget(OccurrenceRef)
    case unexpectedDomainFailure
}

public enum Preparation<Plan: Equatable & Sendable>: Equatable, Sendable {
    case prepared(Plan)
    case notPrepared(PreparationIssue)
}

public struct IntentDraft<Action: ActionSpec>: Equatable, Sendable {
    public let contract: ActionContract
    public let input: Action.Input

    public init(input: Action.Input, contract: ActionContract = Action.definition.contract) {
        self.contract = contract
        self.input = input
    }
}

/// 有限登记直接引用动作声明，避免再维护一份动作身份或任意参数字典。
public enum CompletionActionCatalog {
    public static let definitions = [CompleteOccurrencesAction.definition, CompleteGroupAction.definition]

    public static func resolve(_ contract: ActionContract) -> Result<ActionDefinition, PreparationIssue> {
        guard let definition = definitions.first(where: { $0.contract.id == contract.id }) else {
            return .failure(.unknownAction(contract.id))
        }
        guard definition.contract.version == contract.version else {
            return .failure(.unsupportedVersion(contract, supported: definition.contract.version))
        }
        return .success(definition)
    }
}

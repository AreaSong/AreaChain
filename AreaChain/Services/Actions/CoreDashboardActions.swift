import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreDashboardOperation: String, CaseIterable {
    case show, refresh, drill, more, open, back

    var id: ActionID { .init("dashboard." + rawValue) }
    var chinese: String {
        switch self {
        case .show: "打开"
        case .refresh: "刷新"
        case .drill: "查看明细"
        case .more: "更多"
        case .open: "打开条目"
        case .back: "返回"
        }
    }

    var registration: CommandRegistration {
        let parameters: [CommandParameter] = switch self {
        case .show:
            [.init(key: "zone", type: .text)]
        case .drill:
            [.init(key: "metric", type: .choice(CoreDashboardInput.scopes), required: true, positional: true),
             .init(key: "day", type: .text),
             .init(key: "status", type: .choice(DashboardPlanCategory.allCases.map(\.rawValue))),
             .init(key: "priority", type: .choice(TaskPriority.allCases.map(\.rawValue))),
             .init(key: "tag", type: .target)]
        case .open:
            [.init(key: "target", type: .target, required: true, positional: true)]
        default: []
        }
        return .init(contract: .init(id: id.rawValue, version: self == .drill ? 2 : 1), syntax: .init(
            paths: [["dashboard", rawValue], ["总览", chinese]], parameters: parameters, input: .none, output: .none))
    }
}

struct CoreDashboardInput {
    static let distributionScopes = ["quadrants", "future-plan", "enabled-rules", "tag", "matching-tags", "active-tags"]
    static let scopes = ["today", "trend", "children", "completion", "unknown-completion"] +
        DashboardContentKind.allCases.map(\.rawValue) + distributionScopes
    var source: CoreDashboardSource?
    var zone: String?
    var metric: DashboardMetric?
    var row: DashboardRow?
    var returnID: UUID?
}

@MainActor final class CoreDashboardAction: BaseAction, CoreCommandAction {
    let operation: CoreDashboardOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreDashboardOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation
        self.workspace = workspace
        super.init(id: operation.id, englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") },
            category: .planning, recordsUndo: false)
    }

    func invoke(_ input: CoreDashboardInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, workspace.dashboardAvailable, workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self,
              command.map(workspace.tasks.commandBuffer.matches) != false,
              input.source.map({ $0 == workspace.dashboardSource }) != false else {
            return .init(success: false, messageKey: "core.dashboard.stale")
        }
        do {
            let pending = try workspace.performDashboard(operation, input: input, command: command)
            return .init(success: true, messageKey: pending ? "core.dashboard.loading" : "core.dashboard.ready")
        } catch DashboardReadError.stale {
            workspace.dashboard.report(DashboardReadError.stale)
            return .init(success: false, messageKey: "core.dashboard.stale")
        } catch LibraryTagError.unavailable {
            return .init(success: false, messageKey: "core.dashboard.metricUnavailable")
        } catch {
            return .init(success: false, messageKey: "core.dashboard.invalid")
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        var input = CoreDashboardInput()
        switch operation {
        case .show:
            if case .text(let value) = step.parameters["zone"]?.first { input.zone = value }
        case .drill:
            do { input.metric = try dashboardMetric(step, workspace: workspace) }
            catch LibraryTagError.unavailable { return .init(success: false, messageKey: "core.dashboard.metricUnavailable") }
        case .open:
            guard case .target(let word) = step.parameters["target"]?.first else { throw CoreTaskFailure.invalidInput }
            input.row = try workspace.dashboardTarget(word)
        default: break
        }
        return invoke(input, command: workspace.tasks.commandBuffer.capture(source))
    }

    private func dashboardMetric(_ step: BoundCommandStep, workspace: CoreWorkspaceSession) throws -> DashboardMetric {
        guard case .choice(let metric) = step.parameters["metric"]?.first else { throw CoreTaskFailure.invalidInput }
        let day: CivilDate?
        if case .text(let text) = step.parameters["day"]?.first { day = try CoreRecordDates.explicitDay(text, validation: .storedCivilDate) }
        else { day = nil }
        let status: DashboardPlanCategory?
        if case .choice(let value) = step.parameters["status"]?.first { status = DashboardPlanCategory(rawValue: value) }
        else { status = nil }
        if CoreDashboardInput.distributionScopes.contains(metric) {
            guard day == nil else { throw CoreTaskFailure.invalidInput }
            return .distribution(try distributionMetric(metric, step: step, status: status, workspace: workspace))
        }
        guard step.parameters["priority"] == nil, step.parameters["tag"] == nil else { throw CoreTaskFailure.invalidInput }
        switch metric {
        case "today":
            guard day == nil, let today = workspace.dashboard.currentSnapshot(in: workspace)?.anchor.query.today else {
                throw CoreTaskFailure.invalidInput
            }
            return .plan(.day(today), status ?? .planned)
        case "trend":
            return .plan(day.map(DashboardPlanScope.day) ?? .trend, status ?? .planned)
        case "children":
            guard day == nil else { throw CoreTaskFailure.invalidInput }
            return .plan(.childrenToday, status ?? .planned)
        case "completion":
            guard status == nil else { throw CoreTaskFailure.invalidInput }
            return .completion(day)
        case "unknown-completion":
            guard day == nil, status == nil else { throw CoreTaskFailure.invalidInput }
            return .unknownCompletion
        default:
            guard let kind = DashboardContentKind(rawValue: metric), day == nil, status == nil else { throw CoreTaskFailure.invalidInput }
            return .recent(kind)
        }
    }

    private func distributionMetric(_ name: String, step: BoundCommandStep, status: DashboardPlanCategory?,
                                    workspace: CoreWorkspaceSession) throws -> DashboardDistributionMetric {
        if name == "tag" {
            guard step.parameters["priority"] == nil, status == nil || status == .completed,
                  case .target(let word) = step.parameters["tag"]?.first,
                  let snapshot = workspace.dashboard.currentSnapshot(in: workspace) else { throw CoreTaskFailure.invalidInput }
            let tag: LibraryTag?
            switch try CommandTargetResolver.classify(word, in: .init(library: workspace.library)) {
            case .lookup(.definition(let object)): tag = snapshot.activeTags.first { $0.reference.object == object }
            case .lookup(.name(let name)): tag = snapshot.activeTags.first { $0.key == LibraryTag.key(for: name) }
            default: throw CoreTaskFailure.invalidInput
            }
            guard let tag else { throw LibraryTagError.unavailable }
            return .tag(tag.reference.object, status == .completed ? .completed : .all)
        }
        guard status == nil, step.parameters["tag"] == nil else { throw CoreTaskFailure.invalidInput }
        if name == "quadrants" {
            if case .choice(let priority) = step.parameters["priority"]?.first { return .priority(TaskPriority(rawValue: priority)) }
            return .priority(nil)
        }
        guard step.parameters["priority"] == nil else { throw CoreTaskFailure.invalidInput }
        switch name {
        case "future-plan": return .futurePlan
        case "enabled-rules": return .enabledRules
        case "matching-tags": return .matchingTags
        case "active-tags": return .activeTags
        default: throw CoreTaskFailure.invalidInput
        }
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else {
            throw CoreTaskFailure.invalidInput
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreDashboardActions(workspace: CoreWorkspaceSession) -> [CoreDashboardAction] {
        CoreDashboardOperation.allCases.map { CoreDashboardAction($0, workspace: workspace) }
    }
}

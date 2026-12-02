import ApplicationCore
import Foundation

@MainActor
final class CorePageHelpAction: BaseAction, CoreCommandAction {
    static let actionID = ActionID("help.page")
    private weak var workspace: CoreWorkspaceSession?

    private static let paths = [["help", "page"], ["帮助", "页面"], ["当前页面说明"], ["current", "page", "help"]]
    private static let modes = ["show", "close", "toggle", "显示", "关闭", "切换"]
    var registration: CommandRegistration {
        .init(contract: .init(id: Self.actionID.rawValue, version: 1), syntax: .init(
            paths: Self.paths, parameters: [.init(key: "mode", type: .choice(Self.modes), positional: true)], input: .none, output: .none))
    }

    init(workspace: CoreWorkspaceSession) {
        self.workspace = workspace
        super.init(id: Self.actionID, titleKey: "command.help.page.name", englishTitle: "Current page help",
            chineseTitle: "当前页面说明", commandNames: Self.paths.map { $0.joined(separator: " ") },
            iconName: "info.circle", category: .navigation, parameters: [
                .init(id: "mode", englishName: "Mode", chineseName: "操作", defaultValue: "show", allowedValues: Self.modes),
            ], recordsUndo: false)
    }

    func invoke(_ visible: Bool, from source: WorkspacePageHelpSource? = nil, presentation: UUID? = nil,
                command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, workspace.tasks.documentEditingAvailable, workspace.registry.action(for: id) === self,
              command.map(workspace.tasks.commandBuffer.matches) != false,
              source.map({ $0 == workspace.pageHelpSource }) != false else {
            return .init(success: false, messageKey: "unified.help.page.none")
        }
        let help = workspace.navigation.pageHelp
        if let current = workspace.pageHelpSource {
            guard help.set(visible, source: current, presentation: presentation) else {
                return .init(success: false, messageKey: "unified.help.page.none")
            }
        } else if visible {
            return .init(success: false, messageKey: "unified.help.page.none")
        } else {
            help.clear()
        }
        if let command, workspace.tasks.commandBuffer.matches(command) {
            // 清除已接纳的指令时保留冻结的搜索条件，也不重新盖住当前页面。
            workspace.restoreSearchInput("")
        }
        return .init(success: true, messageKey: visible ? "unified.help.page.shown" : "unified.help.page.closed")
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreContentFailure.invalidTarget }
        let visible: Bool
        switch step.parameters["mode"]?.first {
        case nil, .choice("show"), .choice("显示"): visible = true
        case .choice("close"), .choice("关闭"): visible = false
        case .choice("toggle"), .choice("切换"):
            guard let current = workspace.pageHelpSource else { return .init(success: false, messageKey: "unified.help.page.none") }
            visible = workspace.navigation.pageHelp.presentation(for: current) == nil
        default: throw CoreContentFailure.invalidTarget
        }
        return invoke(visible, command: workspace.tasks.commandBuffer.capture(source))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard context.host == "workspace", case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else {
            throw CoreContentFailure.invalidTarget
        }
        let reply = try performCommand(step, source: arguments.rawInput)
        guard reply.success else { throw ActionExecutionError.executionFailed(reply.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(reply.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func corePageHelpActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        [CorePageHelpAction(workspace: workspace)]
    }
}

import ApplicationCore

/// Core 适配只执行本宿主注册表中的动作，确认时只消费此前捕获的输入代次。
@MainActor final class CorePreferenceCommandHost {
    private weak var registry: ActionRegistry?
    private let commandBuffer: CoreCommandBuffer

    init(registry: ActionRegistry, commandBuffer: CoreCommandBuffer) {
        self.registry = registry; self.commandBuffer = commandBuffer
    }

    func execute(_ action: BaseAction, arguments: ParsedActionArguments, source: String) -> CoreCommandResult {
        guard let registry else { return .init(success: false, messageKey: "core.tasks.invalid") }
        let submitted = commandBuffer.capture(source)
        let isCurrent = { [commandBuffer] in
            commandBuffer.matches(submitted) && registry.action(for: action.id) === action
        }
        guard isCurrent() else { return .init(success: false, messageKey: "pref.feedback.inputChanged") }
        let execute = {
            registry.execute(id: action.id, arguments: arguments, context: .init(isVaultUnlocked: false, allowedExternalPermission: .normal))
        }
        let status: ActionExecutionStatus
        if let preference = action as? AppearanceLanguageAction {
            status = preference.validatingInput(isCurrent, perform: execute)
        } else { status = execute() }
        if status.isSuccess { commandBuffer.acknowledge(submitted) }
        if let message = status.message, !message.isEmpty {
            return .init(success: status.isSuccess, messageKey: "pref.feedback.command", messageArguments: [message])
        }
        return .init(success: status.isSuccess, messageKey: "core.tasks.invalid")
    }
}

@MainActor private final class CorePreferenceHistoryAction: BaseAction, CoreCommandAction {
    private let action: BaseAction
    private let host: CorePreferenceCommandHost
    private let preferences: AppPreferences

    init(action: BaseAction, host: CorePreferenceCommandHost, preferences: AppPreferences) {
        self.action = action; self.host = host; self.preferences = preferences
        super.init(id: action.id, titleKey: action.titleKey, englishTitle: action.englishTitle, chineseTitle: action.chineseTitle,
            commandNames: action.commandNames, iconName: action.iconName, category: action.category, recordsUndo: false)
    }

    var registration: CommandRegistration {
        let chinese = id == .undo ? "撤销" : "重做"
        let aliases = commandNames.filter { $0 != metadata.primaryCommand && $0 != chinese }
        let paths = [[metadata.primaryCommand], [chinese]] + aliases.map { [$0] }
        return .init(contract: .init(id: id.rawValue, version: 1),
            syntax: .init(paths: paths, parameters: [], input: .none, output: .none))
    }

    override func availability(in context: ActionContext) -> ActionAvailability {
        let availability = action.availability(in: context)
        if case .disabled = availability {
            return .disabled(reason: L10n.string(id == .undo ? "pref.feedback.noUndo" : "pref.feedback.noRedo",
                locale: preferences.resolvedLocale))
        }
        return availability
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        try action.perform(arguments: arguments, context: context)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        host.execute(self, arguments: .init(rawInput: source, commandName: metadata.primaryCommand), source: source)
    }
}

extension StandardActionCatalog {
    static func coreAppearanceLanguageActions(preferences: AppPreferences, registry: ActionRegistry,
                                              commandBuffer: CoreCommandBuffer) -> [BaseAction] {
        let host = CorePreferenceCommandHost(registry: registry, commandBuffer: commandBuffer)
        let settings: [BaseAction] = AppearanceLanguageAction.Kind.allCases.map {
            AppearanceLanguageAction(kind: $0, preferences: { preferences }, core: host)
        }
        return settings + [
            CorePreferenceHistoryAction(action: UndoAction(historyStore: registry.historyStore, locale: { preferences.resolvedLocale }),
                host: host, preferences: preferences),
            CorePreferenceHistoryAction(action: RedoAction(historyStore: registry.historyStore, locale: { preferences.resolvedLocale }),
                host: host, preferences: preferences)
        ]
    }
}

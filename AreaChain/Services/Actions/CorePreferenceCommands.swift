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

extension StandardActionCatalog {
    static func coreAppearanceLanguageActions(preferences: AppPreferences, registry: ActionRegistry,
                                              commandBuffer: CoreCommandBuffer) -> [BaseAction] {
        let host = CorePreferenceCommandHost(registry: registry, commandBuffer: commandBuffer)
        return AppearanceLanguageAction.Kind.allCases.map {
            AppearanceLanguageAction(kind: $0, preferences: { preferences }, core: host)
        }
    }
}

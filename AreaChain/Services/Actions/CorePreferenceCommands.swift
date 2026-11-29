import ApplicationCore
import Foundation

/// Core 适配只执行当前宿主和注册表的动作，确认时只消费此前捕获的输入代次。
@MainActor final class CorePreferenceCommandHost {
    private let preferences: AppPreferences
    private weak var registry: ActionRegistry?
    private let commandBuffer: CoreCommandBuffer
    private let isMounted: () -> Bool

    init(preferences: AppPreferences, registry: ActionRegistry, commandBuffer: CoreCommandBuffer, isMounted: @escaping () -> Bool) {
        self.preferences = preferences; self.registry = registry; self.commandBuffer = commandBuffer; self.isMounted = isMounted
    }

    func isCurrent(_ action: BaseAction) -> Bool { isMounted() && registry?.action(for: action.id) === action }

    func execute(_ action: AppearanceLanguageAction, arguments: ParsedActionArguments, source: String) -> CoreCommandResult {
        let submitted = commandBuffer.capture(source)
        let check = { self.isCurrent(action) && self.commandBuffer.matches(submitted) }
        guard let registry, check() else { return .init(success: false, messageKey: "pref.feedback.inputChanged") }
        let status = action.validatingInput(check) {
            registry.execute(id: action.id, arguments: arguments, context: .init(isVaultUnlocked: false, allowedExternalPermission: .normal))
        }
        if status.isSuccess, isCurrent(action) { commandBuffer.acknowledge(submitted) }
        if let message = status.message, !message.isEmpty {
            return .init(success: status.isSuccess, messageKey: "pref.feedback.command", messageArguments: [message])
        }
        return .init(success: status.isSuccess, messageKey: "core.tasks.invalid")
    }

    func performHistory(_ action: CoreBusinessHistoryAction, source: String, filter: CoreBusinessHistoryQuery) -> CoreCommandResult {
        let submitted = commandBuffer.capture(source)
        let check = { self.isCurrent(action) && self.commandBuffer.matches(submitted) }
        guard let registry, check() else { return .init(success: false, messageKey: "pref.feedback.inputChanged") }
        do {
            let result = try preferences.appearanceLanguageHistory.validatingReplay({
                guard check() else { throw CoreContentFailure.invalidTarget }
            }, perform: { try Self.replay(action.operation, store: registry.historyStore, filter: filter) })
            if result.success, isCurrent(action) { commandBuffer.acknowledge(submitted) }
            return result
        } catch let error as ActionExecutionError {
            return .init(success: false, messageKey: "pref.feedback.command", messageArguments: [error.localizedDescription])
        } catch { return .init(success: false, messageKey: "core.history.failed") }
    }

    private static func replay(_ operation: CoreBusinessHistoryOperation, store: ActionHistoryStore,
                               filter: CoreBusinessHistoryQuery) throws -> CoreCommandResult {
        let fallback: String
        switch operation {
        case .undo:
            guard store.canUndo else { return .init(success: false, messageKey: "pref.feedback.noUndo") }
            _ = try store.undo(isVaultUnlocked: false)
            fallback = "pref.feedback.undone"
        case .redo:
            guard store.canRedo else { return .init(success: false, messageKey: "pref.feedback.noRedo") }
            _ = try store.redo(isVaultUnlocked: false)
            fallback = "pref.feedback.redone"
        case .history:
            let lines = store.formattedHistoryLines(keyword: filter.keyword, limit: filter.limit, isVaultUnlocked: false)
            return lines.isEmpty ? .init(success: true, messageKey: "core.history.empty")
                : .init(success: true, messageKey: "pref.feedback.command", messageArguments: [lines.joined(separator: " · ")])
        case .resolve, .retry: return .init(success: false, messageKey: "core.history.appUnavailable")
        }
        if let message = store.lastReplayFeedback {
            return .init(success: true, messageKey: "pref.feedback.command", messageArguments: [message])
        }
        return .init(success: true, messageKey: fallback)
    }
}

extension StandardActionCatalog {
    static func coreAppearanceLanguageActions(preferences: AppPreferences, registry: ActionRegistry,
                                              commandBuffer: CoreCommandBuffer) -> [BaseAction] {
        let host = CorePreferenceCommandHost(preferences: preferences, registry: registry, commandBuffer: commandBuffer, isMounted: { true })
        return coreAppearanceLanguageActions(preferences: preferences, host: host)
    }

    static func coreAppearanceLanguageActions(preferences: AppPreferences, host: CorePreferenceCommandHost) -> [BaseAction] {
        AppearanceLanguageAction.Kind.allCases.map {
            AppearanceLanguageAction(kind: $0, preferences: { preferences }, core: host)
        }
    }

    static func installCorePreferences(_ preferences: AppPreferences, registry: ActionRegistry,
                                       buffer: CoreCommandBuffer, workspace: CoreWorkspaceSession?, isMounted: @escaping () -> Bool) {
        let host = CorePreferenceCommandHost(preferences: preferences, registry: registry, commandBuffer: buffer, isMounted: isMounted)
        registry.register(coreAppearanceLanguageActions(preferences: preferences, host: host))
        registry.register([.history, .undo, .redo].map { CoreBusinessHistoryAction($0, workspace: workspace, preferences: host) })
    }
}

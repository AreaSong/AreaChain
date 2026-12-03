import AppKit
import ApplicationCore
import Observation

struct CoreSearchShortcutSettingTicket {
    let tab: UUID
    let action: ShortcutAction
    let value: OrdinarySearchShortcutSnapshot
}

@MainActor @Observable final class CoreSearchShortcutAction: BaseAction, CoreCommandAction {
    static let actionID: ActionID = "pref.searchShortcut"
    static let managementID: ActionID = "pref.shortcut"
    let managesAll: Bool
    private static let searchPaths = [["search", "shortcut"], ["搜索", "快捷键"]]
    private static let managementPaths = [["shortcut"], ["快捷键"]]
    var registration: CommandRegistration {
        let operations = ["set", "disable", "reset", "设置", "停用", "恢复"] + (managesAll ? ["reset-all", "恢复全部"] : [])
        var parameters: [CommandParameter] = [
            .init(key: "operation", type: .choice(operations), required: true, positional: true)
        ]
        if managesAll {
            parameters.append(.init(key: "action", type: .choice(ShortcutAction.ordinaryManaged.map(\.ordinaryCommandName)), positional: true))
        }
        parameters += [.init(key: "key", type: .text), .init(key: "modifiers", type: .text)]
        return .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(
            paths: managesAll ? Self.managementPaths : Self.searchPaths, parameters: parameters, input: .none, output: .none))
    }
    let store: OrdinarySearchShortcut
    var feedback: OrdinarySearchShortcutResult? { preferences?.ordinaryShortcuts?.feedback }
    var feedbackAction: ShortcutAction? { preferences?.ordinaryShortcuts?.feedbackAction }
    private let target: ManagedWindowTarget
    private weak var registry: ActionRegistry?
    private weak var buffer: CoreCommandBuffer?
    private weak var workspace: CoreWorkspaceSession?
    private weak var navigation: WorkspaceNavigation?
    private weak var preferences: AppPreferences?

    init(target: ManagedWindowTarget, session: OrdinaryLibraryWorkspaceSession, store: OrdinarySearchShortcut, managesAll: Bool = false) {
        self.target = target; self.store = store; self.managesAll = managesAll
        registry = session.registry; buffer = session.commandBuffer; workspace = session.workspace; navigation = session.navigation
        preferences = session.preferences
        let paths = managesAll ? Self.managementPaths : Self.searchPaths
        super.init(id: managesAll ? Self.managementID : Self.actionID,
            titleKey: managesAll ? "tab.shortcuts" : "shortcut.search.setting.title",
            englishTitle: managesAll ? "Shortcuts" : "Search shortcut", chineseTitle: managesAll ? "快捷键" : "搜索快捷键",
            commandNames: paths.map { $0.joined(separator: " ") }, iconName: "keyboard", category: .settings)
    }

    private var active: Bool {
        guard registry?.action(for: id) === self, let window = try? target.resolve().window else { return false }
        return window.isVisible && window.isKeyWindow
    }

    func binding(for action: ShortcutAction) -> OrdinarySearchShortcut? {
        preferences?.ordinaryShortcuts?[action]
    }

    func captureSetting(_ item: ShortcutAction = .search) -> CoreSearchShortcutSettingTicket? {
        guard active, let navigation, navigation.selectedTab == .shortcuts, let binding = binding(for: item) else { return nil }
        return .init(tab: navigation.tabGeneration, action: item, value: binding.capture())
    }

    func apply(_ value: OrdinarySearchShortcutValue, setting: CoreSearchShortcutSettingTicket,
               capturedEvent: NSEvent? = nil) -> OrdinarySearchShortcutResult {
        let current = {
            self.active && self.navigation?.selectedTab == .shortcuts && self.navigation?.tabGeneration == setting.tab
        }
        guard current(), let binding = binding(for: setting.action) else { return .stale }
        let result = if let capturedEvent, OrdinarySearchShortcut.conflicts(capturedEvent, for: setting.action) {
            OrdinarySearchShortcutResult.conflict
        } else {
            change(value, binding: binding, from: setting.value, validate: current)
        }
        if current() { setFeedback(result, item: setting.action) }
        return result
    }

    func resetAllFromPage() {
        guard managesAll, active, navigation?.selectedTab == .shortcuts, let tab = navigation?.tabGeneration else { return }
        let result = resetAll { self.active && self.navigation?.selectedTab == .shortcuts && self.navigation?.tabGeneration == tab }
        setFeedback(result, item: nil)
    }

    private func resetAll(validate: () -> Bool) -> OrdinarySearchShortcutResult {
        var changed = false
        for item in ShortcutAction.ordinaryManaged {
            guard validate(), let binding = binding(for: item) else { return changed ? .partialRestore : .stale }
            let before = binding.capture()
            let result = change(.standard, binding: binding, from: before, validate: validate)
            guard result == .saved else { return changed ? .partialRestore : result }
            changed = changed || before.raw != binding.published.raw
        }
        return .saved
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration == registration else { throw CoreContentFailure.invalidTarget }
        let submission = buffer.capture(source)
        let current = { self.active && buffer.matches(submission) }
        guard current() else { return .init(success: false, messageKey: OrdinarySearchShortcutResult.stale.messageKey) }
        let result: OrdinarySearchShortcutResult, item: ShortcutAction?
        if managesAll, Self.isResetAll(step) {
            item = nil
            result = step.parameters.count == 1 ? resetAll(validate: current) : .invalid
        } else if let binding = commandBinding(step), let value = Self.value(step), current() {
            item = binding.action
            result = change(value, binding: binding, from: binding.capture(), validate: current)
        } else {
            item = nil
            result = current() ? .invalid : .stale
        }
        if current() {
            setFeedback(result, item: item)
            if result == .saved {
                if let workspace { workspace.restoreSearchInput("") }
                else { buffer.acknowledge(submission) }
            }
        }
        return .init(success: result == .saved, messageKey: result.messageKey)
    }

    private func commandBinding(_ step: BoundCommandStep) -> OrdinarySearchShortcut? {
        if !managesAll { return store }
        guard case .choice(let name) = step.parameters["action"]?.first,
              let item = ShortcutAction.ordinaryManaged.first(where: { $0.ordinaryCommandName == name }) else { return nil }
        return binding(for: item)
    }

    private func setFeedback(_ result: OrdinarySearchShortcutResult, item: ShortcutAction?) {
        preferences?.ordinaryShortcuts?.feedback = result
        preferences?.ordinaryShortcuts?.feedbackAction = item
    }

    private func change(_ value: OrdinarySearchShortcutValue, binding: OrdinarySearchShortcut,
                        from before: OrdinarySearchShortcutSnapshot, validate: () -> Bool) -> OrdinarySearchShortcutResult {
        let prior = before.raw.flatMap(binding.decode)
        let reversible = prior != nil && prior?.chord(for: binding.action).map({ binding.rejects($0) }) != true
        let result = binding.apply(value, from: before, validate: validate)
        if result == .saved, reversible { record(binding, from: before, to: binding.published) }
        return result
    }

    private func record(_ store: OrdinarySearchShortcut, from before: OrdinarySearchShortcutSnapshot, to after: OrdinarySearchShortcutSnapshot) {
        guard before.raw != after.raw, let registry, let preferences,
              let original = before.raw.flatMap(store.decode),
              let changed = after.raw.flatMap(store.decode) else { return }
        let locale = preferences.resolvedLocale
        let label = L10n.string(String.LocalizationValue(store.action.ordinarySettingTitleKey), locale: locale)
        let disabled = L10n.string("shortcut.search.setting.disabled", locale: locale)
        let diff = ActionDiff(actionID: id, actionTitle: label, targetTitle: label, changes: [
            .init(field: label, before: original.chord(for: store.action)?.displayName(locale: locale) ?? disabled,
                after: changed.chord(for: store.action)?.displayName(locale: locale) ?? disabled),
        ])
        let replay = { [weak store, weak preferences] (origin: OrdinarySearchShortcutSnapshot, target: OrdinarySearchShortcutSnapshot) in
            guard let store, let preferences else { throw CoreContentFailure.invalidTarget }
            let result = store.replay(from: origin, to: target) {
                (try? preferences.appearanceLanguageHistory.validateReplayContext()) != nil
            }
            guard result == .saved else {
                throw ActionExecutionError.executionFailed(L10n.string(String.LocalizationValue(result.messageKey), locale: locale))
            }
        }
        registry.historyStore.record(diff: diff, message: L10n.string(
            String.LocalizationValue(OrdinarySearchShortcutResult.saved.messageKey), locale: locale),
            undoClosure: { try replay(after, before) }, redoClosure: { try replay(before, after) })
    }

    private static func isResetAll(_ step: BoundCommandStep) -> Bool {
        switch step.parameters["operation"]?.first {
        case .choice("reset-all"), .choice("恢复全部"): true
        default: false
        }
    }

    private static func value(_ step: BoundCommandStep) -> OrdinarySearchShortcutValue? {
        let bare = step.parameters["key"] == nil && step.parameters["modifiers"] == nil
        switch step.parameters["operation"]?.first {
        case .choice("disable"), .choice("停用"): return bare ? .disabled : nil
        case .choice("reset"), .choice("恢复"): return bare ? .standard : nil
        case .choice("set"), .choice("设置"):
            guard case .text(let key) = step.parameters["key"]?.first,
                  case .text(let modifiers) = step.parameters["modifiers"]?.first,
                  let chord = chord(key: key, modifiers: modifiers) else { return nil }
            return .custom(chord)
        default: return nil
        }
    }

    private static func chord(key: String, modifiers: String) -> ShortcutChord? {
        let symbol = key.uppercased()
        let special = ["RETURN": ShortcutKey.returnKey, "TAB": ShortcutKey.tab, "SPACE": ShortcutKey.space]
        guard let code = special[symbol] ?? (UInt32(0)..<128).first(where: { ShortcutKey.symbol(for: $0) == symbol }) else { return nil }
        let flags = ["command": ShortcutModifier.command, "shift": ShortcutModifier.shift,
                     "control": ShortcutModifier.control, "option": ShortcutModifier.option]
        var mask: UInt32 = 0
        for part in modifiers.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
            guard let flag = flags[String(part)], mask & flag == 0 else { return nil }
            mask |= flag
        }
        return ShortcutChord(keyCode: code, modifiers: mask)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard context.host == "workspace", case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else {
            throw CoreContentFailure.invalidTarget
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current), recordsHistory: false)
    }
}

extension StandardActionCatalog {
    static func installCoreSearchShortcut(target: ManagedWindowTarget, session: OrdinaryLibraryWorkspaceSession) -> OrdinarySearchShortcut? {
        guard let store = session.preferences?.ordinarySearchShortcut else { return nil }
        session.registry.register(CoreSearchShortcutAction(target: target, session: session, store: store))
        session.registry.register(CoreSearchShortcutAction(target: target, session: session, store: store, managesAll: true))
        return store
    }
}

extension ShortcutAction {
    var ordinaryCommandName: String {
        switch self {
        case .openWorkspace: "workspace"
        case .openSettings: "settings"
        case .saveDiary: "record-save"
        default: rawValue
        }
    }
}

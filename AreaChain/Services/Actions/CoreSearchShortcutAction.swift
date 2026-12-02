import AppKit
import ApplicationCore
import Observation

struct CoreSearchShortcutSettingTicket {
    let tab: UUID
    let value: OrdinarySearchShortcutSnapshot
}

@MainActor @Observable final class CoreSearchShortcutAction: BaseAction, CoreCommandAction {
    static let actionID: ActionID = "pref.searchShortcut"
    let registration = CommandRegistration(contract: .init(id: "pref.searchShortcut", version: 1),
        syntax: .init(paths: [["search", "shortcut"], ["搜索", "快捷键"]], parameters: [
            .init(key: "operation", type: .choice(["set", "disable", "reset", "设置", "停用", "恢复"]), required: true, positional: true),
            .init(key: "key", type: .text), .init(key: "modifiers", type: .text),
        ], input: .none, output: .none))
    let store: OrdinarySearchShortcut
    private(set) var feedback: OrdinarySearchShortcutResult?
    private let target: ManagedWindowTarget
    private weak var registry: ActionRegistry?
    private weak var buffer: CoreCommandBuffer?
    private weak var workspace: CoreWorkspaceSession?
    private weak var navigation: WorkspaceNavigation?
    private weak var preferences: AppPreferences?

    init(target: ManagedWindowTarget, session: OrdinaryLibraryWorkspaceSession, store: OrdinarySearchShortcut) {
        self.target = target; self.store = store
        registry = session.registry; buffer = session.commandBuffer; workspace = session.workspace; navigation = session.navigation
        preferences = session.preferences
        super.init(id: Self.actionID, titleKey: "shortcut.search.setting.title", englishTitle: "Search shortcut",
            chineseTitle: "搜索快捷键", commandNames: ["search shortcut", "搜索 快捷键"], iconName: "keyboard",
            category: .settings)
    }

    private var active: Bool {
        guard registry?.action(for: id) === self, let window = try? target.resolve().window else { return false }
        return window.isVisible && window.isKeyWindow
    }

    func captureSetting() -> CoreSearchShortcutSettingTicket? {
        guard active, let navigation, navigation.selectedTab == .settings else { return nil }
        return .init(tab: navigation.tabGeneration, value: store.capture())
    }

    func apply(_ value: OrdinarySearchShortcutValue, setting: CoreSearchShortcutSettingTicket,
               capturedEvent: NSEvent? = nil) -> OrdinarySearchShortcutResult {
        let current = {
            self.active && self.navigation?.selectedTab == .settings && self.navigation?.tabGeneration == setting.tab
        }
        guard current() else { return .stale }
        let result = if let capturedEvent, OrdinarySearchShortcut.conflicts(capturedEvent) { OrdinarySearchShortcutResult.conflict }
            else { change(value, from: setting.value, validate: current) }
        if current() { feedback = result }
        return result
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration == registration else { throw CoreContentFailure.invalidTarget }
        let submission = buffer.capture(source)
        guard active, buffer.matches(submission) else { return .init(success: false, messageKey: OrdinarySearchShortcutResult.stale.messageKey) }
        guard let value = Self.value(step) else {
            feedback = .invalid
            return .init(success: false, messageKey: OrdinarySearchShortcutResult.invalid.messageKey)
        }
        let ticket = store.capture()
        guard active, buffer.matches(submission) else { return .init(success: false, messageKey: OrdinarySearchShortcutResult.stale.messageKey) }
        let result = change(value, from: ticket) { self.active && buffer.matches(submission) }
        if active, buffer.matches(submission) {
            feedback = result
            if result == .saved {
                if let workspace { workspace.restoreSearchInput("") }
                else { buffer.acknowledge(submission) }
            }
        }
        return .init(success: result == .saved, messageKey: result.messageKey)
    }

    private func change(_ value: OrdinarySearchShortcutValue, from before: OrdinarySearchShortcutSnapshot,
                        validate: () -> Bool) -> OrdinarySearchShortcutResult {
        let result = store.apply(value, from: before, validate: validate)
        if result == .saved { record(from: before, to: store.published) }
        return result
    }

    private func record(from before: OrdinarySearchShortcutSnapshot, to after: OrdinarySearchShortcutSnapshot) {
        guard before.raw != after.raw, let registry, let preferences,
              let original = before.raw.flatMap(OrdinarySearchShortcutValue.decode),
              let changed = after.raw.flatMap(OrdinarySearchShortcutValue.decode),
              original.chord.map(OrdinarySearchShortcut.conflicts) != true else { return }
        let locale = preferences.resolvedLocale, label = L10n.string("shortcut.search.setting.title", locale: locale)
        let disabled = L10n.string("shortcut.search.setting.disabled", locale: locale)
        let diff = ActionDiff(actionID: id, actionTitle: label, targetTitle: label, changes: [
            .init(field: label, before: original.chord?.displayName(locale: locale) ?? disabled,
                after: changed.chord?.displayName(locale: locale) ?? disabled),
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

    private static func value(_ step: BoundCommandStep) -> OrdinarySearchShortcutValue? {
        switch step.parameters["operation"]?.first {
        case .choice("disable"), .choice("停用"): return step.parameters.count == 1 ? .disabled : nil
        case .choice("reset"), .choice("恢复"): return step.parameters.count == 1 ? .standard : nil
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
        return store
    }
}

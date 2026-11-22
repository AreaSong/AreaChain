import AppKit
import ApplicationCore
import Foundation
import Observation

/// 复用 native window 对象的宿主也必须区分两次打开。
@MainActor @Observable final class WindowPinLifetime {
    private(set) var generation = UUID()
    func advance() { generation = UUID() }
}

enum WindowPinFailure: String, Error {
    case missing, ambiguous, unavailable, changed, failed, invalid
    var messageKey: String { "window.pin." + rawValue }
}

@MainActor final class WindowPinTarget {
    private(set) weak var owner: BaseWindow?
    private weak var window: NSWindow?
    let generation: UUID

    init?(_ owner: BaseWindow) {
        // 视图在 body 中读取这代宿主；重开同一个面板时也会刷新按钮闭包。
        generation = owner.pinLifetime.generation
        guard owner.isOpen, let window = owner.hostedWindow else { return nil }
        self.owner = owner; self.window = window
    }

    func resolve() throws -> (owner: BaseWindow, window: NSWindow) {
        guard let owner, let window, owner.isOpen, owner.hostedWindow === window,
              owner.pinLifetime.generation == generation,
              owner.registry.windows.contains(where: { $0 === owner }) else { throw WindowPinFailure.changed }
        guard owner.supportsPinning else { throw WindowPinFailure.unavailable }
        return (owner, window)
    }
}

@MainActor
enum WindowPinScope {
    case registered(WindowRegistry)
    case owned(registry: WindowRegistry, targets: [WindowPinTarget], current: WindowPinTarget?)

    private var registry: WindowRegistry {
        switch self {
        case .registered(let registry), .owned(let registry, _, _): registry
        }
    }

    func permits(_ target: WindowPinTarget, owner: BaseWindow) -> Bool {
        guard owner.registry === registry else { return false }
        if case .owned(_, let targets, _) = self { return targets.contains { $0 === target } }
        return true
    }

    func resolve(_ targetQuery: String?, all: Bool = false, activeID: String? = nil) throws -> WindowPinTarget {
        let targets: [WindowPinTarget]?
        let currentID: String?
        switch self {
        case .registered(let registry):
            targets = nil
            currentID = activeID ?? registry.lastActivatedWindowID
        case .owned(_, let captured, let current):
            if targetQuery == nil && !all {
                guard let current else { throw WindowPinFailure.missing }
                return current
            }
            targets = captured
            currentID = nil
        }
        let candidates = registry.windows.filter { window in
            window.registry === registry && (targets?.contains { $0.owner === window } ?? true)
        }
        let matches: [BaseWindow]
        if all {
            matches = candidates
        } else if let targetQuery {
            let query = targetQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw WindowPinFailure.missing }
            let exact = candidates.filter { $0.windowID.caseInsensitiveCompare(query) == .orderedSame }
            matches = exact.isEmpty ? registry.resolveWindows(target: query, limitedTo: candidates) : exact
        } else {
            guard let currentID else { throw WindowPinFailure.missing }
            matches = candidates.filter { $0.windowID.caseInsensitiveCompare(currentID) == .orderedSame }
        }
        guard matches.count < 2 else { throw WindowPinFailure.ambiguous }
        guard let match = matches.first,
              let target = targets?.first(where: { $0.owner === match }) ?? WindowPinTarget(match) else {
            throw WindowPinFailure.missing
        }
        return target
    }
}

/// 旧指令、按钮和已装配的 Core 活动窗口都走这一个置顶动作。
@MainActor final class WindowPinAction: BaseAction, CoreCommandAction {
    private let pin: Bool
    private let scope: WindowPinScope
    private let buffer: CoreCommandBuffer?
    private static let pinAliases = ["win-pin", "pin", "top", "置顶", "置顶窗口", "pin-window"]
    private static let unpinAliases = ["win-unpin", "unpin", "untop", "取消置顶", "unpin-window"]
    static let registeredActions = [
        WindowPinAction(pin: true, scope: .registered(.shared)),
        WindowPinAction(pin: false, scope: .registered(.shared)),
    ]

    init(pin: Bool, scope: WindowPinScope, buffer: CoreCommandBuffer? = nil) {
        self.pin = pin; self.scope = scope; self.buffer = buffer
        super.init(id: pin ? "win.pin" : "win.unpin",
            englishTitle: pin ? "Pin Window on Top" : "Unpin Window",
            chineseTitle: pin ? "窗口置顶" : "取消窗口置顶",
            commandNames: pin ? Self.pinAliases : Self.unpinAliases,
            iconName: pin ? "pin.fill" : "pin.slash", category: .window,
            parameters: [ActionParameterSpec(id: "target", englishName: "Window", chineseName: "目标窗口")], recordsUndo: false)
    }

    var registration: CommandRegistration {
        let aliases = pin ? Self.pinAliases : Self.unpinAliases
        return .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(
            paths: [["window", pin ? "pin" : "unpin"], ["窗口", pin ? "置顶" : "取消置顶"]] + aliases.map { [$0] },
            parameters: [.init(key: "target", type: .target, positional: true), .init(key: "all", type: .boolean)],
            input: .none, output: .none))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        let query = arguments.targetQuery ?? arguments.option("target") ?? arguments.positional.first
        do {
            let state = try apply(scope.resolve(query, all: arguments.hasFlag("all"), activeID: context.activeWindowID))
            return .init(message: Self.localized(messageKey(state)))
        } catch let failure as WindowPinFailure {
            throw ActionExecutionError.unavailable(Self.localized(failure.messageKey))
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration.contract.id == id.rawValue else {
            return .init(success: false, messageKey: WindowPinFailure.unavailable.messageKey)
        }
        let submission = buffer.capture(source)
        guard buffer.matches(submission) else { return .init(success: false, messageKey: WindowPinFailure.changed.messageKey) }
        var query: String?
        let value = step.parameters["target"]?.first
        if let value, case .target(let word) = value {
            if word.isQuoted || word.value != "@current" { query = word.value }
        }
        let all = step.parameters["all"]?.first == .boolean(true)
        do {
            guard !all || value == nil else { throw WindowPinFailure.invalid }
            let state = try apply(scope.resolve(query, all: all))
            buffer.acknowledge(submission)
            return .init(success: true, messageKey: messageKey(state))
        } catch let failure as WindowPinFailure {
            return .init(success: false, messageKey: failure.messageKey)
        }
    }

    @discardableResult func apply(_ target: WindowPinTarget) throws -> Bool {
        let (owner, window) = try target.resolve()
        guard scope.permits(target, owner: owner) else { throw WindowPinFailure.unavailable }
        owner.setPinned(pin)
        _ = try target.resolve()
        guard window.level == (pin ? .floating : .normal), owner.isPinned == pin else { throw WindowPinFailure.failed }
        return window.level == .floating
    }

    @discardableResult static func dailyButton(_ target: WindowPinTarget, pinned: Bool? = nil) throws -> Bool {
        let (_, window) = try target.resolve()
        let intended = pinned ?? (window.level != .floating)
        guard let action = registeredActions.first(where: { $0.pin == intended }) else {
            throw WindowPinFailure.unavailable
        }
        return try action.apply(target)
    }

    private func messageKey(_ pinned: Bool) -> String { pinned ? "window.pin.applied" : "window.pin.removed" }
    static func localized(_ key: String) -> String {
        L10n.string(String.LocalizationValue(key), locale: AppPreferences.shared.resolvedLocale)
    }
}

extension CoreWorkspaceSession {
    /// 宿主明确给出自有窗口及可选当前目标；缺省工作台没有该能力。
    func installWindowPinning(registry: WindowRegistry, windows: [BaseWindow], current: BaseWindow? = nil) {
        let targets = windows.compactMap { window -> WindowPinTarget? in
            guard window.registry === registry, registry.windows.contains(where: { $0 === window }) else { return nil }
            return WindowPinTarget(window)
        }
        let scope = WindowPinScope.owned(registry: registry, targets: targets, current: targets.first { $0.owner === current })
        self.registry.register([WindowPinAction(pin: true, scope: scope, buffer: tasks.commandBuffer),
                                WindowPinAction(pin: false, scope: scope, buffer: tasks.commandBuffer)])
    }
}

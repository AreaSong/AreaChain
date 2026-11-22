import AppKit
import ApplicationCore
import Foundation

enum WindowPinFailure: String, Error {
    case unavailable, failed
    var messageKey: String { "window.pin." + rawValue }
}

/// 旧指令、按钮和已装配的 Core 活动窗口都走这一个置顶动作。
@MainActor final class WindowPinAction: BaseAction, CoreCommandAction {
    private let pin: Bool
    private let scope: ManagedWindowScope
    private let buffer: CoreCommandBuffer?
    private static let pinAliases = ["win-pin", "pin", "top", "置顶", "置顶窗口", "pin-window"]
    private static let unpinAliases = ["win-unpin", "unpin", "untop", "取消置顶", "unpin-window"]
    static let registeredActions = [
        WindowPinAction(pin: true, scope: .registered(.shared)),
        WindowPinAction(pin: false, scope: .registered(.shared)),
    ]

    init(pin: Bool, scope: ManagedWindowScope, buffer: CoreCommandBuffer? = nil) {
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
            try ManagedWindowCommandTarget.validateLegacy(arguments)
            let state = try apply(scope.resolve(query, all: arguments.hasFlag("all"), activeID: context.activeWindowID))
            return .init(message: localizedWindowFeedback(messageKey(state)))
        } catch let failure as WindowPinFailure {
            throw ActionExecutionError.unavailable(localizedWindowFeedback(failure.messageKey))
        } catch let failure as ManagedWindowFailure {
            throw ActionExecutionError.unavailable(localizedWindowFeedback(failure.messageKey))
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration.contract.id == id.rawValue else {
            return .init(success: false, messageKey: WindowPinFailure.unavailable.messageKey)
        }
        let submission = buffer.capture(source)
        guard buffer.matches(submission) else { return .init(success: false, messageKey: ManagedWindowFailure.changed.messageKey) }
        do {
            let selection = try ManagedWindowCommandTarget(step)
            let state = try apply(scope.resolve(selection.query, all: selection.all))
            buffer.acknowledge(submission)
            return .init(success: true, messageKey: messageKey(state))
        } catch let failure as WindowPinFailure {
            return .init(success: false, messageKey: failure.messageKey)
        } catch let failure as ManagedWindowFailure {
            return .init(success: false, messageKey: failure.messageKey)
        }
    }

    @discardableResult func apply(_ target: ManagedWindowTarget) throws -> Bool {
        let (owner, window) = try target.resolve()
        guard scope.permits(target, owner: owner), owner.supportsPinning else { throw WindowPinFailure.unavailable }
        owner.setPinned(pin)
        _ = try target.resolve()
        guard window.level == (pin ? .floating : .normal), owner.isPinned == pin else { throw WindowPinFailure.failed }
        return window.level == .floating
    }

    @discardableResult static func dailyButton(_ target: ManagedWindowTarget, pinned: Bool? = nil) throws -> Bool {
        let (_, window) = try target.resolve()
        let intended = pinned ?? (window.level != .floating)
        guard let action = registeredActions.first(where: { $0.pin == intended }) else {
            throw WindowPinFailure.unavailable
        }
        return try action.apply(target)
    }

    private func messageKey(_ pinned: Bool) -> String { pinned ? "window.pin.applied" : "window.pin.removed" }
}

extension CoreWorkspaceSession {
    /// 宿主明确给出自有窗口及可选当前目标；缺省工作台没有该能力。
    func installWindowPinning(registry: WindowRegistry, windows: [BaseWindow], current: BaseWindow? = nil) {
        let scope = ManagedWindowScope.capture(registry: registry, windows: windows, current: current)
        self.registry.register([WindowPinAction(pin: true, scope: scope, buffer: tasks.commandBuffer),
                                WindowPinAction(pin: false, scope: scope, buffer: tasks.commandBuffer)])
    }
}

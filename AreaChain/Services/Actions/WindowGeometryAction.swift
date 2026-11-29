import AppKit
import ApplicationCore
import Foundation

enum WindowGeometryFailure: String, Error {
    case invalidSize, sizeLimit, resizeFailed, noScreen, centerFailed
    var messageKey: String { "window.geometry." + rawValue }
}

@MainActor final class WindowGeometryAction: BaseAction, CoreCommandAction {
    enum Operation { case resize, center }

    private let operation: Operation
    private let scope: ManagedWindowScope
    private let buffer: CoreCommandBuffer?
    private weak var commandRegistry: ActionRegistry?
    private let visibleFrame: @MainActor () -> NSRect?
    private static let resizeAliases = ["win-size", "resize", "size", "窗口尺寸", "窗口大小", "window-size"]
    private static let centerAliases = ["win-center", "center", "窗口居中", "center-window"]
    static let registeredActions = [
        WindowGeometryAction(.resize, scope: .registered(.shared)),
        WindowGeometryAction(.center, scope: .registered(.shared)),
    ]

    init(_ operation: Operation, scope: ManagedWindowScope, buffer: CoreCommandBuffer? = nil, commandRegistry: ActionRegistry? = nil,
         visibleFrame: @escaping @MainActor () -> NSRect? = { AppWindows.activeScreenVisibleFrame() }) {
        self.operation = operation; self.scope = scope; self.buffer = buffer; self.visibleFrame = visibleFrame
        self.commandRegistry = commandRegistry
        let resize = operation == .resize
        let target = ActionParameterSpec(id: "target", englishName: "Window", chineseName: "目标窗口")
        let preset = ActionParameterSpec(id: "preset", englishName: "Preset or WxH", chineseName: "预设或宽高",
            defaultValue: "standard", allowedValues: ["compact", "standard", "expanded", "wide", "tall"])
        super.init(id: resize ? "win.resize" : "win.center",
            englishTitle: resize ? "Resize Window" : "Center Window",
            chineseTitle: resize ? "调整窗口尺寸" : "窗口居中",
            commandNames: resize ? Self.resizeAliases : Self.centerAliases,
            iconName: resize ? "arrow.up.left.and.arrow.down.right" : "viewfinder",
            category: .window, parameters: resize ? [preset, target] : [target], recordsUndo: false)
    }

    var registration: CommandRegistration {
        let resize = operation == .resize
        let aliases = resize ? Self.resizeAliases : Self.centerAliases
        var parameters = [CommandParameter(key: "target", type: .target, positional: true),
                          .init(key: "all", type: .boolean)]
        if resize { parameters.insert(.init(key: "preset", type: .text, positional: true), at: 0) }
        return .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(
            paths: [["window", resize ? "resize" : "center"], ["窗口", resize ? "尺寸" : "居中"]] + aliases.map { [$0] },
            parameters: parameters, input: .none, output: .none))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        do {
            try ManagedWindowCommandTarget.validateLegacy(arguments)
            let separatesPreset = operation == .resize && arguments.option("preset") == nil
            let preset = arguments.option("preset") ?? (separatesPreset ? arguments.positional.first : nil)
            let positionalTargets = separatesPreset ? arguments.positional.dropFirst() : arguments.positional[...]
            let queries = [arguments.targetQuery, arguments.option("target")].compactMap { $0 } + Array(positionalTargets)
            let all = arguments.hasFlag("all")
            guard queries.count <= 1, !all || queries.isEmpty else { throw ManagedWindowFailure.invalid }
            let target = try scope.resolve(queries.first, all: all, activeID: context.activeWindowID)
            if buffer != nil, !isRegistered { throw ManagedWindowFailure.changed }
            let screen = visibleFrame()
            if buffer != nil, !isRegistered { throw ManagedWindowFailure.changed }
            let result = try apply(target, preset: preset, screen: screen)
            let locale = AppPreferences.shared.resolvedLocale
            return .init(message: L10n.format(result.messageKey, locale: locale, arguments: result.messageArguments))
        } catch let failure as ManagedWindowFailure {
            throw ActionExecutionError.unavailable(localizedWindowFeedback(failure.messageKey))
        } catch let failure as WindowGeometryFailure {
            throw ActionExecutionError.unavailable(localizedWindowFeedback(failure.messageKey))
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration == registration else {
            return .init(success: false, messageKey: ManagedWindowFailure.missing.messageKey)
        }
        let submission = buffer.capture(source)
        guard isRegistered, buffer.matches(submission) else { return .init(success: false, messageKey: ManagedWindowFailure.changed.messageKey) }
        do {
            let selection = try ManagedWindowCommandTarget(step)
            let target = try scope.resolve(selection.query, all: selection.all)
            _ = try target.resolve()
            let preset = step.parameters["preset"]?.first.flatMap { value -> String? in
                if case .text(let text) = value { return text }
                return nil
            }
            let screen = visibleFrame()
            guard isRegistered, buffer.matches(submission) else { throw ManagedWindowFailure.changed }
            let result = try apply(target, preset: preset, screen: screen)
            if isRegistered { buffer.acknowledge(submission) }
            return result
        } catch let failure as ManagedWindowFailure {
            return .init(success: false, messageKey: failure.messageKey)
        } catch let failure as WindowGeometryFailure {
            return .init(success: false, messageKey: failure.messageKey)
        }
    }

    private var isRegistered: Bool { commandRegistry?.action(for: id) === self }

    static func install(in registry: ActionRegistry, scope: ManagedWindowScope, buffer: CoreCommandBuffer,
                        visibleFrame: @escaping @MainActor () -> NSRect?) {
        registry.register([.resize, .center].map {
            WindowGeometryAction($0, scope: scope, buffer: buffer, commandRegistry: registry, visibleFrame: visibleFrame)
        })
    }

    private func apply(_ target: ManagedWindowTarget, preset: String?, screen: NSRect?) throws -> CoreCommandResult {
        let (owner, window) = try target.resolve()
        guard scope.permits(target, owner: owner) else { throw ManagedWindowFailure.missing }
        switch operation {
        case .resize:
            let size = try WindowSizeInput.parse(preset, in: screen)
            let reported = owner.resize(width: size.width, height: size.height)
            _ = try target.resolve()
            let actual = window.contentRect(forFrameRect: window.frame).size
            guard actual == reported, actual.width.isFinite, actual.height.isFinite,
                  actual.width > 0, actual.height > 0 else { throw WindowGeometryFailure.resizeFailed }
            return .init(success: true, messageKey: "window.geometry.resized", messageArguments: [
                Self.dimensionText(actual.width), Self.dimensionText(actual.height)
            ])
        case .center:
            guard let screen, !screen.isEmpty, screen.size.width.isFinite, screen.size.height.isFinite,
                  screen.midX.isFinite, screen.midY.isFinite else {
                throw WindowGeometryFailure.noScreen
            }
            let centered = AppWindows.centerWindow(window, in: screen)
            _ = try target.resolve()
            guard centered else { throw WindowGeometryFailure.centerFailed }
            return .init(success: true, messageKey: "window.geometry.centered")
        }
    }

    private static func dimensionText(_ points: CGFloat) -> String {
        Double(points).formatted(.number.grouping(.never).precision(.fractionLength(0...3))
            .locale(Locale(identifier: "en_US_POSIX")))
    }
}

private enum WindowSizeInput {
    static let compact = NSSize(width: 900, height: 620)
    static let standard = NSSize(width: 1120, height: 740)
    static let expanded = NSSize(width: 1360, height: 800)
    static let tall = NSSize(width: 1000, height: 920)

    static func parse(_ input: String?, in screen: NSRect?) throws -> NSSize {
        let token = (input ?? "standard").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch token {
        case "compact", "紧凑": return compact
        case "standard", "标准": return standard
        case "wide", "expanded", "宽屏", "展开": return expanded
        case "tall", "修长": return tall
        default: break
        }
        let parts = token.replacingOccurrences(of: "*", with: "x").split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]),
              width.isFinite, height.isFinite, width >= 240, height >= 180 else { throw WindowGeometryFailure.invalidSize }
        // 当前显示器和原有预设形成输入保护包络；较小屏幕也能继续使用原预设。
        let available: NSSize
        if let screen, screen.size.width.isFinite, screen.size.height.isFinite, !screen.isEmpty {
            available = screen.size
        } else {
            available = .zero
        }
        let maximumWidth = max(expanded.width, available.width)
        let maximumHeight = max(tall.height, available.height)
        guard width <= maximumWidth, height <= maximumHeight else { throw WindowGeometryFailure.sizeLimit }
        return NSSize(width: width, height: height)
    }
}

extension CoreWorkspaceSession {
    func installWindowGeometry(registry: WindowRegistry, windows: [BaseWindow], current: BaseWindow? = nil,
                               visibleFrame: @escaping @MainActor () -> NSRect? = { AppWindows.activeScreenVisibleFrame() }) {
        let scope = ManagedWindowScope.capture(registry: registry, windows: windows, current: current)
        WindowGeometryAction.install(in: self.registry, scope: scope, buffer: tasks.commandBuffer, visibleFrame: visibleFrame)
    }
}

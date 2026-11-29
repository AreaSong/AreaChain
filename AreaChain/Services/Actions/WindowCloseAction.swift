import AppKit
import ApplicationCore
import Foundation

enum WindowCloseSubmission {
    case core(CoreCommandBuffer, CoreCommandSubmission)
    case legacy(UnifiedSearchController, UnifiedSearchBuffer, ActionRegistry, ManagedWindowTarget?)
}

private enum WindowCloseFailure: Error {
    case blocked, unsupported, unconfirmed, partial(closed: Int, remaining: Int)

    var feedback: CoreCommandResult {
        switch self {
        case .blocked: .init(success: false, messageKey: "window.close.blocked")
        case .unsupported: .init(success: false, messageKey: "window.close.unsupported")
        case .unconfirmed: .init(success: false, messageKey: "window.close.unconfirmed")
        case .partial(let closed, let remaining):
            .init(success: false, messageKey: "window.close.partial", messageArguments: [String(closed), String(remaining)])
        }
    }
}

@MainActor final class WindowCloseAction: BaseAction, CoreCommandAction {
    static let registeredAction = WindowCloseAction(scope: .registered(.shared))
    private static let aliases = ["win-close", "close-win", "close-window", "close", "wclose", "关闭窗口"]
    private let scope: ManagedWindowScope
    private let buffer: CoreCommandBuffer?
    private weak var commandRegistry: ActionRegistry?
    private var legacyInput: WindowCloseSubmission?

    init(scope: ManagedWindowScope, buffer: CoreCommandBuffer? = nil, commandRegistry: ActionRegistry? = nil) {
        self.scope = scope; self.buffer = buffer
        self.commandRegistry = commandRegistry
        super.init(id: "win.close", englishTitle: "Close Window", chineseTitle: "关闭窗口", commandNames: Self.aliases,
            iconName: "xmark.square", category: .window,
            parameters: [ActionParameterSpec(id: "target", englishName: "Window", chineseName: "目标窗口")], recordsUndo: false)
    }

    var registration: CommandRegistration {
        .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(
            paths: [["window", "close"], ["窗口", "关闭"]] + Self.aliases.map { [$0] },
            parameters: [.init(key: "target", type: .target, positional: true), .init(key: "all", type: .boolean)],
            input: .none, output: .none))
    }

    func withLegacyInput(_ submission: WindowCloseSubmission, perform: () -> ActionExecutionStatus) -> ActionExecutionStatus {
        let previous = legacyInput
        legacyInput = submission
        defer { legacyInput = previous }
        return perform()
    }

    func freezeCurrentTarget() -> ManagedWindowTarget? { try? scope.resolve(nil) }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        let submission = legacyInput
        legacyInput = nil
        let result: CoreCommandResult
        do {
            try ManagedWindowCommandTarget.validateLegacy(arguments)
            let flags = arguments.flags.map { $0.lowercased() }
            let names = arguments.options.keys.map { $0.lowercased() }
            let all = try Self.bulkOption(arguments.option("all"))
            let targets = [arguments.targetQuery, arguments.option("target"),
                           arguments.positional.isEmpty ? nil : arguments.joinedPositional].compactMap { $0 }
            guard flags.allSatisfy({ $0 == "all" }), names.allSatisfy({ $0 == "all" || $0 == "target" }),
                  !ActionCLIParser.hasRepeatedOption("all", in: arguments.rawInput),
                  targets.count <= 1, !all || targets.isEmpty else { throw ManagedWindowFailure.invalid }
            result = try close(target: targets.first, all: all, activeID: context.activeWindowID, submission: submission)
        } catch { result = Self.failure(error) }
        let message = L10n.format(result.messageKey, locale: AppPreferences.shared.resolvedLocale, arguments: result.messageArguments)
        guard result.success else { throw ActionExecutionError.unavailable(message) }
        return .init(message: message)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration == registration else { return WindowCloseFailure.unsupported.feedback }
        guard commandRegistry?.action(for: id) === self else { return Self.failure(ManagedWindowFailure.changed) }
        let submission = buffer.capture(source)
        guard buffer.matches(submission) else { return Self.failure(ManagedWindowFailure.changed) }
        do {
            let selection = try ManagedWindowCommandTarget(step)
            let result = try close(target: selection.query, all: selection.all, submission: .core(buffer, submission))
            buffer.acknowledge(submission)
            return result
        } catch { return Self.failure(error) }
    }

    private func close(target: String?, all: Bool, activeID: String? = nil, submission: WindowCloseSubmission?) throws -> CoreCommandResult {
        let tickets: [ManagedWindowTarget]
        if case .legacy(_, _, _, let frozen?) = submission {
            guard target == nil, !all else { throw ManagedWindowFailure.invalid }
            tickets = [frozen]
        } else { tickets = try all ? scope.closeBatch() : [scope.resolve(target, activeID: activeID)] }
        let effects = try tickets.map { ($0, try validate($0, submission: submission).1) }
        let ordered = closeWithSourceLast(effects, submission: submission)
        var closed = 0
        for ticket in ordered {
            do {
                try apply(ticket, submission: submission)
                closed += 1
            } catch {
                if closed == 0 { throw error }
                throw WindowCloseFailure.partial(closed: closed, remaining: tickets.count - closed)
            }
        }
        return .init(success: true, messageKey: "window.close.completed", messageArguments: [String(closed)])
    }

    private func closeWithSourceLast(_ effects: [(ManagedWindowTarget, NSWindow)],
                                     submission: WindowCloseSubmission?) -> [ManagedWindowTarget] {
        guard case .legacy(let controller, _, _, _) = submission, let window = controller.inputReset.state?.field?.window else {
            return effects.map(\.0)
        }
        return effects.filter { $0.1 !== window }.map(\.0) + effects.filter { $0.1 === window }.map(\.0)
    }

    private func validate(_ ticket: ManagedWindowTarget, submission: WindowCloseSubmission?) throws -> (BaseWindow, NSWindow) {
        switch submission {
        case .core(let source, let command):
            guard source === buffer, source.matches(command), commandRegistry?.action(for: id) === self else { throw ManagedWindowFailure.changed }
        case .legacy(let controller, let source, let registry, _):
            guard controller.validatesWindowCloseInput(source), registry.action(for: id) === self else { throw ManagedWindowFailure.changed }
        case nil: break
        }
        let (owner, window) = try ticket.resolve()
        guard scope.permits(ticket, owner: owner), window.delegate === owner,
              window.styleMask.contains(.closable) else { throw WindowCloseFailure.unsupported }
        guard window.attachedSheet == nil, !owner.isManagedCloseRequest,
              (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              !owner.hasUnsavedChangesForWindowClose(excluding: submission) else { throw WindowCloseFailure.blocked }
        return (owner, window)
    }

    private func apply(_ ticket: ManagedWindowTarget, submission: WindowCloseSubmission?) throws {
        let (owner, window) = try validate(ticket, submission: submission)
        let proof = NativeCloseProof()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { proof.observed = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let hidden = owner.performManagedClose(window)
        guard owner.mountLifetime.generation != ticket.generation, !window.isVisible,
              proof.observed || (hidden && owner.hostedWindow === window && !owner.isOpen) else { throw WindowCloseFailure.unconfirmed }
    }

    private static func failure(_ error: Error) -> CoreCommandResult {
        if let error = error as? WindowCloseFailure { return error.feedback }
        return .init(success: false, messageKey: (error as? ManagedWindowFailure ?? .invalid).messageKey)
    }

    private static func bulkOption(_ option: String?) throws -> Bool {
        switch option?.lowercased() {
        case nil, "false", "0", "no": return false
        case "true", "1", "yes": return true
        default: throw ManagedWindowFailure.invalid
        }
    }
}

extension UnifiedSearchCLISession {
    @discardableResult
    func executeAction(id: ActionID, controller: UnifiedSearchController, source: UnifiedSearchBuffer,
                       closeTarget: ManagedWindowTarget? = nil) -> ActionExecutionStatus {
        StandardActionCatalog.bootstrapIfNeeded()
        if id.rawValue == "win.close", closeTarget == nil {
            let message = localizedWindowFeedback(ManagedWindowFailure.changed.messageKey)
            statusMessage = message; isErrorStatus = true
            return .failed(message)
        }
        let name = ActionRegistry.shared.action(for: id)?.commandNames.first ?? id.rawValue
        return execute(input: "/\(name)", controller: controller, source: source, closeTarget: closeTarget)
    }
}

@MainActor private final class NativeCloseProof {
    var observed = false
}

extension CoreWorkspaceSession {
    func installWindowClosing(registry: WindowRegistry, windows: [BaseWindow], current: BaseWindow? = nil) {
        let scope = ManagedWindowScope.capture(registry: registry, windows: windows, current: current)
        self.registry.register(WindowCloseAction(scope: scope, buffer: tasks.commandBuffer, commandRegistry: self.registry))
    }

    func hasWindowCloseProtection(excluding submission: WindowCloseSubmission?) -> Bool {
        let buffer = tasks.commandBuffer
        if !buffer.text.isEmpty {
            guard case .core(let source, let command) = submission, source === buffer, buffer.matches(command) else { return true }
        }
        if tasks.hasPendingWrite || !tasks.createTitle.isEmpty || !tasks.createBody.isEmpty ||
            tasks.editDrafts.values.contains(where: { $0.isDirty || $0.reminderDraft.isDirty || $0.document.pending != nil }) || records.hasPendingRequests ||
            records.creator.isDirty || records.drafts.values.contains(where: \.isDirty) { return true }
        if tableImport.work != nil || pipeline.requiresSettlement || businessHistory?.isBusy == true || collections?.canClose == false ||
            tags?.canClose == false ||
            bookmarks?.closeIssue != nil || clipboard?.canClose == false || resourceWork != nil || resourceDelivery?.canClose == false { return true }
        if let resources, resources.hasPendingRequests || resources.creator.isDirty || resources.drafts.values.contains(where: \.isDirty) { return true }
        if let imageEdits, imageEdits.isBusy || imageEdits.hasDraftPersistenceWork || !imageEdits.pendingReferences.isEmpty ||
            imageEdits.draftPersistence?.hasUnresolvedWrites == true ||
            imageEdits.drafts.values.contains(where: { $0.isDirty || $0.hasUnacknowledgedInput }) { return true }
        if let ocr, ocr.isBusy || !ocr.pendingJobs.isEmpty || ocr.outputs?.hasUnsavedInput(jobs: ocr.jobs) == true ||
            ocr.drafts.values.contains(where: \.isDirty) { return true }
        return capture?.hasUnsettledWindowInput == true
    }
}

import AppKit
import ApplicationCore

struct CoreSearchFocusContext: Equatable {
    let registry: ObjectIdentifier
    let buffer: ObjectIdentifier
    let port: UUID?

    init(registry: ActionRegistry, buffer: CoreCommandBuffer, port: UUID?) {
        self.registry = ObjectIdentifier(registry)
        self.buffer = ObjectIdentifier(buffer)
        self.port = port
    }
}

@MainActor final class CoreSearchFocusField {
    weak var view: DaybookAppKitTextField?
    let context: CoreSearchFocusContext
    let mount: UUID
    let closePopovers: () -> Void

    init?(_ view: DaybookAppKitTextField, context: CoreSearchFocusContext, closePopovers: @escaping () -> Void) {
        guard let mount = view.commandFocusMount else { return nil }
        self.view = view; self.context = context; self.mount = mount; self.closePopovers = closePopovers
    }

    func resolve(in window: NSWindow) -> DaybookAppKitTextField? {
        guard let view, view.commandFocusMount == mount, view.window === window, view.isEnabled, view.isEditable,
              !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return nil }
        return view
    }
}

struct CoreSearchFocusTicket: Equatable {
    let context: CoreSearchFocusContext
    let mount: UUID
}

@MainActor struct CoreSearchFocusOpening {
    let id = UUID()
    let action: CoreSearchFocusAction
    let context: CoreSearchFocusContext
    let priorMount: UUID?
    let accepts: () -> Bool
}

@MainActor final class CoreSearchFocusAction: BaseAction, CoreCommandAction {
    static let actionID: ActionID = "nav.focusSearch"
    let registration = CommandRegistration(contract: .init(id: "nav.focusSearch", version: 1),
        syntax: .init(paths: [["focus-search"], ["聚焦搜索"]], parameters: [], input: .none, output: .none))
    private let target: ManagedWindowTarget
    private weak var registry: ActionRegistry?
    private weak var buffer: CoreCommandBuffer?
    private weak var workspace: CoreWorkspaceSession?
    private let requiresWorkspace: Bool

    init(target: ManagedWindowTarget, registry: ActionRegistry, buffer: CoreCommandBuffer, workspace: CoreWorkspaceSession?) {
        self.target = target; self.registry = registry; self.buffer = buffer; self.workspace = workspace
        requiresWorkspace = workspace != nil
        super.init(id: Self.actionID, titleKey: "shortcut.search", englishTitle: "Focus Search",
            chineseTitle: "聚焦搜索", commandNames: ["focus-search", "聚焦搜索"],
            iconName: "magnifyingglass", category: .navigation, recordsUndo: false)
    }

    private var currentContext: CoreSearchFocusContext? {
        guard let registry, let buffer, registry.action(for: id) === self,
              !requiresWorkspace || workspace?.tasks.documentEditingAvailable == true else { return nil }
        return .init(registry: registry, buffer: buffer, port: workspace?.tasks.documentPortGeneration)
    }

    private func currentField() -> (WorkspacePanelWindow, CoreSearchFocusField, DaybookAppKitTextField)? {
        guard let context = currentContext, let window = (try? target.resolve().window) as? WorkspacePanelWindow,
              window.isVisible, window.isKeyWindow, let mounted = window.coreSearchFocusField, mounted.context == context,
              let field = mounted.resolve(in: window) else { return nil }
        return (window, mounted, field)
    }

    func capture() -> CoreSearchFocusTicket? {
        guard let (_, mounted, _) = currentField() else { return nil }
        return .init(context: mounted.context, mount: mounted.mount)
    }

    func deferAfterOpening(_ window: WorkspacePanelWindow, navigation: WorkspaceNavigation, retainMountedFocus: Bool = false) {
        guard let context = currentContext, let buffer, (try? target.resolve().window) === window else { return }
        if retainMountedFocus {
            guard let (_, _, field) = currentField(), let editor = field.currentEditor() as? NSTextView,
                  window.firstResponder === editor, !DaybookTextEditing.isProtected(editor) else { return }
        } else {
            guard !window.isKeyWindow || window.coreSearchFocusField == nil,
                  !(window.firstResponder is NSTextView) else { return }
        }
        let input = buffer.capture(buffer.text), tab = navigation.tabGeneration
        let originalResponder = window.firstResponder, deadline = ContinuousClock.now + .seconds(1)
        let previous = window.coreSearchFocusField.flatMap { $0.context == context ? $0.mount : nil }
        let opening = CoreSearchFocusOpening(
            action: self, context: context, priorMount: previous
        ) { [weak self, weak window, weak buffer, weak navigation, weak originalResponder] in
            guard let self, let window, let buffer, let navigation, self.currentContext == context,
                  ContinuousClock.now < deadline, (try? self.target.resolve().window) === window,
                  navigation.tabGeneration == tab, buffer.matches(input) else { return false }
            let responder = window.firstResponder
            return responder === originalResponder || responder === window || responder === window.contentView ||
                responder === window.coreSearchFocusField?.view?.currentEditor()
        }
        window.coreSearchFocusOpening = opening
        window.resumeSearchFocusAfterOpening()
        let id = opening.id
        Task { [weak window] in
            try? await Task.sleep(for: .seconds(1))
            if window?.coreSearchFocusOpening?.id == id { window?.coreSearchFocusOpening = nil }
        }
    }

    func invoke(ticket: CoreSearchFocusTicket? = nil, command: CoreCommandSubmission? = nil,
                validateShortcut: (() -> Bool)? = nil) -> CoreCommandResult {
        let unavailable = CoreCommandResult(success: false, messageKey: "search.focus.unavailable")
        guard let buffer, validateShortcut?() != false, command.map(buffer.matches) != false, let (window, mounted, field) = currentField(),
              ticket.map({ $0 == .init(context: mounted.context, mount: mounted.mount) }) != false,
              (window.firstResponder as? NSTextView).map(DaybookTextEditing.isProtected) != true,
              field.focusForCommand?() == true else { return unavailable }
        // AppKit 转移焦点时可能同步执行回调，须再次核对原挂载。
        guard let (verifiedWindow, verifiedMount, verifiedField) = currentField(),
              verifiedWindow === window, verifiedField === field,
              verifiedMount.context == mounted.context, verifiedMount.mount == mounted.mount,
              let editor = field.currentEditor(), window.firstResponder === editor,
              validateShortcut?() != false else { return unavailable }
        verifiedMount.closePopovers()
        if let command, buffer.matches(command) {
            if let workspace { workspace.restoreSearchInput("") }
            else { buffer.acknowledge(command) }
        }
        return .init(success: true, messageKey: "search.focus.succeeded")
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration == registration else { throw CoreContentFailure.invalidTarget }
        return invoke(command: buffer.capture(source))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard context.host == "workspace", case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else {
            throw CoreContentFailure.invalidTarget
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension PanelWindowController {
    func installSearchFocus(_ target: ManagedWindowTarget, registry: ActionRegistry,
                            buffer: CoreCommandBuffer, workspace: CoreWorkspaceSession?) {
        guard let panel = hostedWindow as? WorkspacePanelWindow else { return }
        let action = StandardActionCatalog.coreSearchFocus(target: target, registry: registry, buffer: buffer, workspace: workspace)
        registry.register(action)
        panel.coreSearchFocusAction = action
    }
}

extension WorkspacePanelWindow {
    func resumeSearchFocusAfterOpening() {
        guard let opening = coreSearchFocusOpening, isKeyWindow, let mounted = coreSearchFocusField,
              opening.context == mounted.context else { return }
        coreSearchFocusOpening = nil
        guard opening.priorMount.map({ $0 == mounted.mount }) != false else { return }
        let ticket = CoreSearchFocusTicket(context: mounted.context, mount: mounted.mount)
        // 原生字段挂载也会发生在 SwiftUI 更新中，这里等本次布局返回。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.coreSearchFocusAction === opening.action, opening.accepts() else { return }
            _ = opening.action.invoke(ticket: ticket)
        }
    }
}

extension StandardActionCatalog {
    static func coreSearchFocus(target: ManagedWindowTarget, registry: ActionRegistry,
                                buffer: CoreCommandBuffer, workspace: CoreWorkspaceSession?) -> CoreSearchFocusAction {
        CoreSearchFocusAction(target: target, registry: registry, buffer: buffer, workspace: workspace)
    }
}

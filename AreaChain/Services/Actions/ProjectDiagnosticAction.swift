import AppKit
import ApplicationCore

@MainActor
final class ProjectDiagnosticAction: BaseAction, CoreCommandAction {
    static let actionID: ActionID = "diagnostics.report"

    enum Operation: String {
        case export, reveal

        init?(argument: String) {
            switch argument {
            case "export", "导出": self = .export
            case "reveal", "显示": self = .reveal
            default: return nil
            }
        }

        var arguments: ParsedActionArguments {
            .init(rawInput: "/diagnostics " + rawValue, commandName: "diagnostics", positional: [rawValue])
        }
    }

    @MainActor final class OrdinaryMount {
        private weak var shell: OrdinaryLibraryWorkspaceSession?
        private weak var registry: ActionRegistry?
        weak var buffer: CoreCommandBuffer?
        weak var navigation: WorkspaceNavigation?
        private let target: ManagedWindowTarget

        init(shell: OrdinaryLibraryWorkspaceSession, target: ManagedWindowTarget) {
            self.shell = shell; self.target = target
            registry = shell.registry; buffer = shell.commandBuffer; navigation = shell.navigation
        }

        func matches(_ action: ProjectDiagnosticAction, requiresKey: Bool) -> Bool {
            guard let shell, let registry, let buffer, let navigation, registry.action(for: action.id) === action,
                  shell.registry === registry, shell.commandBuffer === buffer, shell.navigation === navigation,
                  let window = try? target.resolve().window else { return false }
            return window.isVisible && (!requiresKey || window.isKeyWindow)
        }
    }

    let diagnostics: ProjectDiagnostics
    private let locale: @MainActor () -> Locale
    private let mount: OrdinaryMount?

    var registration: CommandRegistration {
        .init(contract: .init(id: Self.actionID.rawValue, version: 1), syntax: .init(paths: [["diagnostics"], ["诊断"]],
            parameters: [.init(key: "operation", type: .choice(["export", "reveal", "导出", "显示"]), required: true, positional: true)],
            input: .none, output: .none))
    }

    init(diagnostics: ProjectDiagnostics, locale: @escaping @MainActor () -> Locale = { AppPreferences.shared.resolvedLocale },
         mount: OrdinaryMount? = nil) {
        self.diagnostics = diagnostics
        self.locale = locale
        self.mount = mount
        super.init(id: Self.actionID, titleKey: "project.diagnostics.title", englishTitle: "Diagnostic report",
            chineseTitle: "诊断报告", commandNames: ["diagnostics", "诊断"], iconName: "doc.text.magnifyingglass",
            category: .settings, parameters: [
                .init(id: "operation", englishName: "Operation", chineseName: "操作", required: true, allowedValues: ["export", "reveal"])
            ], recordsUndo: false)
    }

    override func availability(in context: ActionContext) -> ActionAvailability {
        diagnostics.available && (mount?.matches(self, requiresKey: true) ?? true)
            ? .available : .disabled(reason: localized("project.diagnostics.unavailable"))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard diagnostics.available, mount == nil else { throw ActionExecutionError.unavailable(localized("project.diagnostics.unavailable")) }
        let nlp = arguments.inlineNLP
        guard arguments.targetQuery == nil, arguments.positional.count == 1, arguments.options.isEmpty, arguments.flags.isEmpty,
              nlp.tags.isEmpty, nlp.notes.isEmpty, nlp.remindMinutes == nil, !nlp.hasPriorityToken,
              let operation = Operation(argument: arguments.positional[0]) else {
            throw ActionExecutionError.executionFailed(localized("project.diagnostics.invalidInput"))
        }
        let result = execute(operation, isCurrent: { true })
        guard result.success else { throw ActionExecutionError.executionFailed(localized(result.messageKey)) }
        return .init(message: localized(result.messageKey))
    }

    func captureSetting(requiresKey: Bool = true) -> UUID? {
        guard let mount, mount.matches(self, requiresKey: requiresKey), let navigation = mount.navigation,
              navigation.selectedTab == .settings else { return nil }
        return navigation.tabGeneration
    }

    func invokeSetting(_ operation: Operation, tab: UUID, owner: UUID) {
        _ = execute(operation, isCurrent: { self.captureSetting() == tab && self.diagnostics.ownsPreview(owner) })
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let mount, let buffer = mount.buffer, step.registration == registration,
              let values = step.parameters["operation"], values.count == 1,
              case .choice(let value) = values[0], let operation = Operation(argument: value) else {
            throw CoreContentFailure.invalidTarget
        }
        let submitted = buffer.capture(source), tab = mount.navigation?.tabGeneration
        let language = locale().identifier
        let current = {
            mount.matches(self, requiresKey: true) && mount.navigation?.tabGeneration == tab
                && buffer.matches(submitted) && self.locale().identifier == language
        }
        let result = execute(operation, isCurrent: current)
        if result.success, current() { buffer.acknowledge(submitted) }
        return result
    }

    private func execute(_ operation: Operation, isCurrent: @escaping () -> Bool) -> CoreCommandResult {
        let language = locale()
        let validate = { isCurrent() && (self.mount == nil || self.locale().identifier == language.identifier) }
        guard validate() else { return .init(success: false, messageKey: "project.diagnostics.unavailable") }
        do {
            switch operation {
            case .export: try diagnostics.export(locale: language, matchingPreviewLocale: mount != nil, isCurrent: validate)
            case .reveal: try diagnostics.reveal(isCurrent: validate)
            }
            return .init(success: true, messageKey: operation == .export ? "project.diagnostics.saved" : "project.diagnostics.revealed")
        } catch {
            let key = validate() ? diagnostics.messageKey ?? "project.diagnostics.failed" : "project.diagnostics.unavailable"
            return .init(success: false, messageKey: key)
        }
    }

    private func localized(_ key: String) -> String {
        L10n.string(String.LocalizationValue(key), locale: locale())
    }
}

extension StandardActionCatalog {
    static func installOrdinaryDiagnostics(_ shell: OrdinaryLibraryWorkspaceSession, window: ManagedWindowTarget) {
        guard let diagnostics = shell.diagnostics, let preferences = shell.preferences else { return }
        shell.registry.register([ProjectDiagnosticAction(diagnostics: diagnostics, locale: { preferences.resolvedLocale },
            mount: .init(shell: shell, target: window))])
    }
}

import Foundation

@MainActor
final class ProjectDiagnosticAction: BaseAction {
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

    private let diagnostics: ProjectDiagnostics
    private let locale: @MainActor () -> Locale

    init(diagnostics: ProjectDiagnostics, locale: @escaping @MainActor () -> Locale = { AppPreferences.shared.resolvedLocale }) {
        self.diagnostics = diagnostics
        self.locale = locale
        super.init(id: Self.actionID, titleKey: "project.diagnostics.title", englishTitle: "Diagnostic report",
            chineseTitle: "诊断报告", commandNames: ["diagnostics", "诊断"], iconName: "doc.text.magnifyingglass",
            category: .settings, parameters: [
                .init(id: "operation", englishName: "Operation", chineseName: "操作", required: true, allowedValues: ["export", "reveal"])
            ], recordsUndo: false)
    }

    override func availability(in context: ActionContext) -> ActionAvailability {
        diagnostics.available ? .available : .disabled(reason: localized("project.diagnostics.unavailable"))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard diagnostics.available else { throw ActionExecutionError.unavailable(localized("project.diagnostics.unavailable")) }
        let nlp = arguments.inlineNLP
        guard arguments.targetQuery == nil, arguments.positional.count == 1, arguments.options.isEmpty, arguments.flags.isEmpty,
              nlp.tags.isEmpty, nlp.notes.isEmpty, nlp.remindMinutes == nil, !nlp.hasPriorityToken,
              let operation = Operation(argument: arguments.positional[0]) else {
            throw ActionExecutionError.executionFailed(localized("project.diagnostics.invalidInput"))
        }
        do {
            switch operation {
            case .export: try diagnostics.export(locale: locale())
            case .reveal: try diagnostics.reveal()
            }
        } catch {
            throw ActionExecutionError.executionFailed(localized(diagnostics.messageKey ?? "project.diagnostics.failed"))
        }
        return .init(message: localized(diagnostics.messageKey ?? "project.diagnostics.failed"))
    }

    private func localized(_ key: String) -> String {
        L10n.string(String.LocalizationValue(key), locale: locale())
    }
}

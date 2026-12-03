import ApplicationCore
import Foundation

struct CoreCommandHelpEntry: Identifiable {
    let registration: CommandRegistration
    let action: BaseAction
    let title: String
    let category: ActionCategory
    let prefix: String
    let aliases: [String]
    let synopsis: String

    var id: String { registration.contract.id }
    var prefillText: String { prefix + " " }

    @MainActor func isCurrent(in registry: ActionRegistry) -> Bool {
        let current = registry.action(for: .init(id))
        guard current === action, let core = current as? any CoreCommandAction else { return false }
        return core.registration == registration
    }
}

/// 帮助与补全只投影已经注册的同一声明，不解析或执行输入。
@MainActor enum CoreCommandCatalog {
    static func entries(registry: ActionRegistry, locale: Locale, input: String) -> [CoreCommandHelpEntry] {
        let chinese = locale.identifier.hasPrefix("zh")
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return registry.allActions.compactMap { action in
            guard let core = action as? any CoreCommandAction else { return nil }
            let registration = core.registration
            let declaration = registration.syntax
            let paths = declaration.paths.map { "/" + $0.joined(separator: " ") }
            let matches = paths.filter { !query.hasPrefix("/") || query == "/" || $0.hasPrefix(query) || query.hasPrefix($0 + " ") }
            guard let prefix = matches.first(where: { hasChinese($0) == chinese }) ?? matches.first else { return nil }
            let alternatives = (core as? CoreDocumentAction)?.kind.indexAlternatives ?? [:]
            let parameters = synopsis(declaration.parameters, alternatives: alternatives)
            return .init(registration: registration, action: action, title: action.metadata.localizedTitle(for: locale),
                category: action.metadata.category, prefix: prefix, aliases: paths.filter { $0 != prefix },
                synopsis: ([prefix] + parameters).joined(separator: " "))
        }
    }

    private static func hasChinese(_ path: String) -> Bool {
        path.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }

    private static func synopsis(_ parameters: [CommandParameter], alternatives: [String: String]) -> [String] {
        parameters.compactMap { parameter in
            guard !alternatives.values.contains(parameter.key) else { return nil }
            if let index = alternatives[parameter.key] {
                let choice = "--\(index) <1+> | --\(parameter.key) <UUID>"
                return parameter.key == "before" ? "[\(choice)]" : "(\(choice))"
            }
            let name: String
            if parameter.positional, case .choice = parameter.type { name = value(parameter.type) }
            else if parameter.positional { name = "<\(parameter.key)>" }
            else { name = "--\(parameter.key) " + value(parameter.type) }
            let displayed = parameter.multiple ? name + " …" : name
            return parameter.required ? displayed : "[\(displayed)]"
        }
    }

    private static func value(_ type: CommandValueType) -> String {
        switch type {
        case .choice(let values): return "<" + values.joined(separator: "|") + ">"
        case .boolean: return "<true|false>"
        case .target: return "<target>"
        case .text: return "<text>"
        case .unsignedInteger: return "<number>"
        }
    }
}

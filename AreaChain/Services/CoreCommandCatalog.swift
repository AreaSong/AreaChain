import ApplicationCore
import Foundation

struct CoreCommandHelpEntry: Identifiable {
    let id: String
    let prefix: String
    let synopsis: String
}

/// 帮助与补全只投影已经注册的同一声明，不解析或执行输入。
@MainActor enum CoreCommandCatalog {
    static func entries(registry: ActionRegistry, locale: Locale, input: String) -> [CoreCommandHelpEntry] {
        let chinese = locale.identifier.hasPrefix("zh")
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return registry.allActions.compactMap { $0 as? any CoreCommandAction }.compactMap { action in
            let declaration = action.registration.syntax
            guard let path = declaration.paths.dropFirst(chinese ? 1 : 0).first else { return nil }
            let prefix = "/" + path.joined(separator: " ")
            guard query.isEmpty || query == "/" || prefix.hasPrefix(query) || query.hasPrefix(prefix + " ") else { return nil }
            let alternatives = (action as? CoreDocumentAction)?.kind.indexAlternatives ?? [:]
            let parameters = synopsis(declaration.parameters, alternatives: alternatives)
            return .init(id: action.registration.contract.id, prefix: prefix,
                synopsis: ([prefix] + parameters).joined(separator: " "))
        }
    }

    private static func synopsis(_ parameters: [CommandParameter], alternatives: [String: String]) -> [String] {
        parameters.compactMap { parameter in
            guard !alternatives.values.contains(parameter.key) else { return nil }
            if let index = alternatives[parameter.key] {
                let choice = "--\(index) <1+> | --\(parameter.key) <UUID>"
                return parameter.key == "before" ? "[\(choice)]" : "(\(choice))"
            }
            let name = parameter.positional ? "<\(parameter.key)>" : "--\(parameter.key) " + value(parameter.type)
            return parameter.required ? name : "[\(name)]"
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

public enum BoundCommandValue: Equatable, Sendable, Codable {
    case target(CommandWord), text(String), boolean(Bool), unsignedInteger(UInt), choice(String)
}

public struct BoundCommandStep: Equatable, Sendable, Codable {
    public let registration: CommandRegistration
    public let parameters: [String: [BoundCommandValue]]
}

public struct BoundCommandPipeline: Equatable, Sendable {
    public let syntax: CommandPipeline
    public let steps: [BoundCommandStep]
}

/// 统一词法树与声明驱动绑定；业务准备前先检查整条管道，不执行任何步骤。
public enum CommandBinder {
    public static let maximumSteps = 32

    public static func bind(_ pipeline: CommandPipeline, registrations: [CommandRegistration]) throws -> BoundCommandPipeline {
        guard pipeline.steps.count <= maximumSteps else { throw CommandIssue.pipelineTooLong(limit: maximumSteps) }
        try validate(registrations)
        let steps = try pipeline.steps.enumerated().map {
            try bindStep($0.element, registrations: registrations, allowsSlash: $0.offset > 0)
        }
        for index in steps.indices.dropFirst() {
            guard steps[index - 1].registration.syntax.output == steps[index].registration.syntax.input,
                  steps[index].registration.syntax.input != .none else {
                throw CommandIssue.pipelineTypeMismatch(step: index)
            }
            if case .insteadOfParameter(let key)? = steps[index].registration.syntax.pipelineInput, steps[index].parameters[key] != nil {
                throw CommandIssue.pipelineParameterConflict(step: index, parameter: key)
            }
        }
        if steps.first?.registration.syntax.pipelineInput == .required { throw CommandIssue.pipelineInputRequired(step: 0) }
        return BoundCommandPipeline(syntax: pipeline, steps: steps)
    }

    private static func validate(_ registrations: [CommandRegistration]) throws {
        var actions: Set<String> = []
        var paths: Set<[String]> = []
        for registration in registrations {
            let syntax = registration.syntax
            guard actions.insert(registration.contract.id).inserted, !syntax.paths.isEmpty else {
                throw CommandIssue.invalidRegistration(registration.contract.id)
            }
            for path in syntax.paths {
                guard !path.isEmpty, path.allSatisfy({ !$0.isEmpty }), paths.insert(path).inserted else {
                    throw CommandIssue.invalidRegistration(registration.contract.id)
                }
            }
            let keys = syntax.parameters.map(\.key)
            let positionals = syntax.parameters.filter(\.positional)
            guard Set(keys).count == keys.count, keys.allSatisfy({ !$0.isEmpty }),
                  !positionals.dropLast().contains(where: \.multiple) else {
                throw CommandIssue.invalidRegistration(registration.contract.id)
            }
            if syntax.pipelineInput != nil, syntax.input == .none { throw CommandIssue.invalidRegistration(registration.contract.id) }
            if case .insteadOfParameter(let key)? = syntax.pipelineInput,
               !syntax.parameters.contains(where: { $0.key == key && $0.required && !$0.multiple }) {
                throw CommandIssue.invalidRegistration(registration.contract.id)
            }
        }
    }

    private static func bindStep(_ step: CommandStep, registrations: [CommandRegistration],
                                 allowsSlash: Bool) throws -> BoundCommandStep {
        let matches = registrations.flatMap { registration in
            registration.syntax.paths.compactMap { path -> (CommandRegistration, Int)? in
                guard path.count <= step.words.count else { return nil }
                let names = step.words.prefix(path.count).enumerated().map { index, word in
                    allowsSlash && index == 0 && word.value.hasPrefix("/") ? String(word.value.dropFirst()) : word.value
                }
                guard !step.words.prefix(path.count).contains(where: \.isQuoted), names == path else { return nil }
                return (registration, path.count)
            }
        }.sorted { $0.1 > $1.1 }
        guard let match = matches.first, matches.filter({ $0.1 == match.1 }).count == 1 else {
            throw CommandIssue.unknownCommand(step.words.first?.range ?? .init(offset: 0, length: 0))
        }
        let arguments = Array(step.words.dropFirst(match.1))
        let pipedParameter: String?
        if allowsSlash, case .insteadOfParameter(let key)? = match.0.syntax.pipelineInput { pipedParameter = key }
        else { pipedParameter = nil }
        let parameters = try bindArguments(arguments, declaration: match.0.syntax, pipedParameter: pipedParameter)
        return BoundCommandStep(registration: match.0, parameters: parameters)
    }

    private static func bindArguments(_ words: [CommandWord], declaration: CommandDeclaration,
                                      pipedParameter: String?) throws -> [String: [BoundCommandValue]] {
        var result: [String: [BoundCommandValue]] = [:]
        var cursor = 0
        var options = true
        let positionals = declaration.parameters.filter(\.positional)
        while cursor < words.count {
            let word = words[cursor]
            cursor += 1
            if options && !word.isQuoted && word.value == "--" { options = false; continue }
            if options && word.isOption {
                let (name, inline) = word.separatingOption()
                let key = String(name.dropFirst(2))
                guard let parameter = declaration.parameters.first(where: { $0.key == key }) else {
                    throw CommandIssue.unknownOption(key, word.range)
                }
                let value = try optionValue(parameter, inline: inline, words: words, cursor: &cursor, at: word.range)
                try append(value, parameter: parameter, to: &result, at: word.range)
            } else {
                guard let parameter = positionals.first(where: { $0.multiple || result[$0.key] == nil }) else {
                    throw CommandIssue.unexpectedPositional(word.range)
                }
                try append(convert(word, as: parameter.type), parameter: parameter, to: &result, at: word.range)
            }
        }
        for parameter in declaration.parameters where parameter.required && result[parameter.key] == nil && parameter.key != pipedParameter {
            throw CommandIssue.missingParameter(parameter.key)
        }
        return result
    }

    private static func optionValue(_ parameter: CommandParameter, inline: CommandWord?, words: [CommandWord],
                                    cursor: inout Int, at range: CommandSourceRange) throws -> BoundCommandValue {
        if let inline { return try convert(inline, as: parameter.type) }
        if parameter.type == .boolean {
            if cursor < words.count, ["true", "false"].contains(words[cursor].value), !words[cursor].isOption {
                let value = try convert(words[cursor], as: .boolean)
                cursor += 1
                return value
            }
            return .boolean(true)
        }
        guard cursor < words.count, !words[cursor].isOption else { throw CommandIssue.missingValue(parameter.key, range) }
        let value = try convert(words[cursor], as: parameter.type)
        cursor += 1
        return value
    }

    private static func append(_ value: BoundCommandValue, parameter: CommandParameter,
                               to result: inout [String: [BoundCommandValue]], at range: CommandSourceRange) throws {
        guard parameter.multiple || result[parameter.key] == nil else {
            throw CommandIssue.duplicateParameter(parameter.key, range)
        }
        result[parameter.key, default: []].append(value)
    }

    private static func convert(_ word: CommandWord, as type: CommandValueType) throws -> BoundCommandValue {
        switch type {
        case .target: return .target(word)
        case .text: return .text(word.value)
        case .boolean:
            if word.value == "true" { return .boolean(true) }
            if word.value == "false" { return .boolean(false) }
        case .unsignedInteger:
            if !word.value.isEmpty, word.value.allSatisfy({ $0.isASCII && $0.isNumber }), let number = UInt(word.value) {
                return .unsignedInteger(number)
            }
        case .choice(let choices):
            if choices.contains(word.value) { return .choice(word.value) }
        }
        throw CommandIssue.invalidValue(word.value, word.range)
    }
}

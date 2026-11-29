public enum CommandValueType: Equatable, Sendable, Codable {
    case target, text, boolean, unsignedInteger, choice([String])
}

public struct CommandParameter: Equatable, Sendable, Codable {
    public let key: String
    public let type: CommandValueType
    public let multiple: Bool
    public let required: Bool
    public let positional: Bool

    public init(key: String, type: CommandValueType, multiple: Bool = false,
                required: Bool = false, positional: Bool = false) {
        self.key = key; self.type = type; self.multiple = multiple
        self.required = required; self.positional = positional
    }
}

public enum CommandPortType: String, Equatable, Sendable, Codable {
    case none, occurrenceTargets, completionPreview, text, contentSearch, taskSearchMatches
}

/// 声明前序产物是必需输入，或是一个现有命令参数的唯一替代来源。
public enum CommandPipelineInput: Equatable, Sendable, Codable {
    case required
    case insteadOfParameter(String)
}

public struct CommandDeclaration: Equatable, Sendable, Codable {
    public let paths: [[String]]
    public let parameters: [CommandParameter]
    public let input: CommandPortType
    public let output: CommandPortType
    public let pipelineInput: CommandPipelineInput?

    public init(paths: [[String]], parameters: [CommandParameter], input: CommandPortType, output: CommandPortType,
                pipelineInput: CommandPipelineInput? = nil) {
        self.paths = paths; self.parameters = parameters; self.input = input; self.output = output
        self.pipelineInput = pipelineInput
    }
}

public struct CommandRegistration: Equatable, Sendable, Codable {
    public let contract: ActionContract
    public let syntax: CommandDeclaration

    public init(contract: ActionContract, syntax: CommandDeclaration) { self.contract = contract; self.syntax = syntax }
}

extension CompletionActionCatalog {
    public static var commands: [CommandRegistration] {
        definitions.map { .init(contract: $0.contract, syntax: $0.command) }
    }
}

enum CompletionCommandDeclarations {
    static let ordinary = CommandDeclaration(paths: [["task", "complete"], ["事项", "完成"]], parameters: [
        .init(key: "target", type: .target, multiple: true, required: true, positional: true),
        .init(key: "scope", type: .choice(["explicit", "all-known", "all-matching"])),
        .init(key: "version", type: .unsignedInteger)
    ], input: .occurrenceTargets, output: .completionPreview)

    static let group = CommandDeclaration(paths: [["task", "complete-group"], ["事项", "整组完成"]], parameters: [
        .init(key: "target", type: .target, required: true, positional: true),
        .init(key: "version", type: .unsignedInteger)
    ], input: .occurrenceTargets, output: .completionPreview)
}

public struct CommandSourceRange: Equatable, Sendable, Codable {
    /// Unicode scalar 偏移，供宿主按原文转换为平台光标范围，不以 UTF-8 字节截断中文。
    public let offset: Int
    public let length: Int

    public init(offset: Int, length: Int) { self.offset = offset; self.length = length }
}

public struct CommandFragment: Equatable, Sendable, Codable {
    public enum Quoting: String, Equatable, Sendable, Codable { case unquoted, single, double }
    public let value: String
    public let quoting: Quoting
}

public struct CommandWord: Equatable, Sendable, Codable {
    public let fragments: [CommandFragment]
    public let range: CommandSourceRange
    public var value: String { fragments.map(\.value).joined() }
    public var isQuoted: Bool { fragments.contains { $0.quoting != .unquoted } }
    var isOption: Bool { fragments.first?.quoting == .unquoted && fragments.first?.value.hasPrefix("--") == true }

    func separatingOption() -> (String, CommandWord?) {
        guard let first = fragments.first, let equals = first.value.firstIndex(of: "=") else { return (value, nil) }
        let name = String(first.value[..<equals])
        let remaining = String(first.value[first.value.index(after: equals)...])
        var parts = Array(fragments.dropFirst())
        if !remaining.isEmpty || parts.isEmpty { parts.insert(.init(value: remaining, quoting: .unquoted), at: 0) }
        return (name, CommandWord(fragments: parts, range: range))
    }
}

public struct CommandStep: Equatable, Sendable {
    public let words: [CommandWord]
}

public struct CommandPipeline: Equatable, Sendable {
    public let source: String
    public let steps: [CommandStep]
}

public enum CommandDocument: Equatable, Sendable {
    case search(String)
    case help
    case command(CommandPipeline)
}

public enum CommandIssue: Error, Equatable, Sendable {
    case unclosedQuote(CommandSourceRange)
    case invalidEscape(String, CommandSourceRange)
    case unsupportedOperator(String, CommandSourceRange)
    case emptyStep(CommandSourceRange)
    case unknownCommand(CommandSourceRange)
    case invalidRegistration(String)
    case unknownOption(String, CommandSourceRange)
    case duplicateParameter(String, CommandSourceRange)
    case missingValue(String, CommandSourceRange)
    case missingParameter(String)
    case unexpectedPositional(CommandSourceRange)
    case invalidValue(String, CommandSourceRange)
    case pipelineTypeMismatch(step: Int)
    case pipelineInputRequired(step: Int)
    case pipelineParameterConflict(step: Int, parameter: String)
    case pipelineTooLong(limit: Int)
    case pipelineExecutionUnavailable
    case invalidReference(String)
    case missingTarget(String)
    case ambiguousTarget(String)
    case missingContext(String)
    case preparation(PreparationIssue)
}

enum CommandToken: Equatable {
    case word(CommandWord)
    case pipe(CommandSourceRange)
}

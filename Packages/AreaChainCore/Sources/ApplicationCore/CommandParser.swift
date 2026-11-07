public enum CommandParser {
    public static func parse(_ source: String) throws -> CommandDocument {
        let scalars = Array(source.unicodeScalars)
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }), scalars[first] == "/" else {
            return .search(source)
        }
        let tokens = try CommandLexer.tokenize(source, startingAt: first + 1)
        guard !tokens.isEmpty else { return .help }
        var steps: [CommandStep] = []
        var words: [CommandWord] = []
        for token in tokens {
            switch token {
            case .word(let word): words.append(word)
            case .pipe(let range):
                guard !words.isEmpty else { throw CommandIssue.emptyStep(range) }
                steps.append(CommandStep(words: words))
                words = []
            }
        }
        guard !words.isEmpty else { throw CommandIssue.emptyStep(.init(offset: scalars.count, length: 0)) }
        steps.append(CommandStep(words: words))
        return .command(CommandPipeline(source: source, steps: steps))
    }
}

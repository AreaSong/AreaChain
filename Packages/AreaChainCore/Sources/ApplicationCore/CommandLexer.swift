enum CommandLexer {
    static func tokenize(_ source: String, startingAt start: Int) throws -> [CommandToken] {
        let scalars = Array(source.unicodeScalars)
        var cursor = start
        var result: [CommandToken] = []
        while cursor < scalars.count {
            if scalars[cursor].properties.isWhitespace { cursor += 1; continue }
            if scalars[cursor] == "|" {
                result.append(.pipe(.init(offset: cursor, length: 1)))
                cursor += 1
                continue
            }
            if scalars[cursor] == ">" || scalars[cursor] == ";" {
                throw CommandIssue.unsupportedOperator(String(scalars[cursor]), .init(offset: cursor, length: 1))
            }
            result.append(.word(try word(scalars, cursor: &cursor)))
        }
        return result
    }

    private static func word(_ scalars: [Unicode.Scalar], cursor: inout Int) throws -> CommandWord {
        let start = cursor
        var fragments: [CommandFragment] = []
        while cursor < scalars.count {
            let scalar = scalars[cursor]
            if scalar.properties.isWhitespace || scalar == "|" || scalar == ">" || scalar == ";" { break }
            if scalar == "\"" || scalar == "'" {
                fragments.append(try quoted(scalars, cursor: &cursor))
            } else {
                var value = ""
                while cursor < scalars.count {
                    let next = scalars[cursor]
                    if next.properties.isWhitespace || ["|", ">", ";", "\"", "'"].contains(next) { break }
                    value.unicodeScalars.append(next)
                    cursor += 1
                }
                fragments.append(.init(value: value, quoting: .unquoted))
            }
        }
        return CommandWord(fragments: fragments, range: .init(offset: start, length: cursor - start))
    }

    private static func quoted(_ scalars: [Unicode.Scalar], cursor: inout Int) throws -> CommandFragment {
        let start = cursor
        let quote = scalars[cursor]
        cursor += 1
        var value = ""
        while cursor < scalars.count {
            let scalar = scalars[cursor]
            if scalar == quote {
                cursor += 1
                return .init(value: value, quoting: quote == "'" ? .single : .double)
            }
            if scalar == "\\" && quote == "\"" {
                value.unicodeScalars.append(try escape(scalars, cursor: &cursor))
            } else {
                value.unicodeScalars.append(scalar)
                cursor += 1
            }
        }
        throw CommandIssue.unclosedQuote(.init(offset: start, length: cursor - start))
    }

    private static func escape(_ scalars: [Unicode.Scalar], cursor: inout Int) throws -> Unicode.Scalar {
        let start = cursor
        cursor += 1
        guard cursor < scalars.count else {
            throw CommandIssue.invalidEscape("\\", .init(offset: start, length: 1))
        }
        let scalar = scalars[cursor]
        cursor += 1
        switch scalar {
        case "\\", "\"": return scalar
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        default: throw CommandIssue.invalidEscape(String(scalar), .init(offset: start, length: 2))
        }
    }
}

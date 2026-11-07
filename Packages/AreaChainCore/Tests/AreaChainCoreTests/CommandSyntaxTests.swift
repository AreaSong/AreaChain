import ApplicationCore
import XCTest

final class CommandSyntaxTests: XCTestCase {
    func testBoundedLongUnicodeLiteralIsNotTruncated() throws {
        let literal = String(repeating: "中文|/ > //🙂", count: 1_000)
        let pipeline = try CommandExamples.pipeline("/transform '\(literal)'")
        XCTAssertEqual(pipeline.steps.count, 1)
        XCTAssertEqual(pipeline.steps[0].words[1].value, literal)
        XCTAssertEqual(pipeline.steps[0].words[1].range.length, literal.unicodeScalars.count + 2)
    }

    func testOrdinaryTextRemainsExactSearchIncludingCommandLikeData() throws {
        for text in ["task complete", " 中文 | /task complete > x ", "", "\nhello\nworld", "https://example.com/a"] {
            XCTAssertEqual(try CommandParser.parse(text), .search(text))
        }
        XCTAssertEqual(try CommandParser.parse(" \n /  \t"), .help)
    }

    func testQuotesEmptyStringsUnicodeAndLiteralSymbolsSurviveAST() throws {
        let source = #"/transform "中文 | > // https://x" '' '原样\n' """#
        let pipeline = try CommandExamples.pipeline(source)
        XCTAssertEqual(pipeline.source, source)
        XCTAssertEqual(pipeline.steps.count, 1)
        XCTAssertEqual(pipeline.steps[0].words.map(\.value), ["transform", "中文 | > // https://x", "", #"原样\n"#, ""])
        XCTAssertEqual(pipeline.steps[0].words.map(\.isQuoted), [false, true, true, true, true])
        XCTAssertEqual(pipeline.steps[0].words[1].range.offset, 11)
    }

    func testDoubleQuoteEscapesHaveAnExplicitClosedVocabulary() throws {
        let pipeline = try CommandExamples.pipeline(#"/transform "a\nb\rc\td\\e\"f""#)
        XCTAssertEqual(pipeline.steps[0].words[1].value, "a\nb\rc\td\\e\"f")
        XCTAssertThrowsError(try CommandParser.parse(#"/x "\q""#)) {
            XCTAssertEqual($0 as? CommandIssue, .invalidEscape("q", .init(offset: 4, length: 2)))
        }
        XCTAssertThrowsError(try CommandParser.parse("/x \"abc")) {
            XCTAssertEqual($0 as? CommandIssue, .unclosedQuote(.init(offset: 3, length: 4)))
        }
        XCTAssertThrowsError(try CommandParser.parse("/x 'abc")) {
            XCTAssertEqual($0 as? CommandIssue, .unclosedQuote(.init(offset: 3, length: 4)))
        }
    }

    func testOutsideNewlineIsWhitespaceInsideNewlineIsDataNotAnotherCommand() throws {
        let pipeline = try CommandExamples.pipeline("/transform\n\"第一行\n/task complete\"\n'尾行'")
        XCTAssertEqual(pipeline.steps.count, 1)
        XCTAssertEqual(pipeline.steps[0].words.map(\.value), ["transform", "第一行\n/task complete", "尾行"])
    }

    func testPipelinesKeepStepsAndRejectEmptyStepsAndLegacyOperator() throws {
        let pipeline = try CommandExamples.pipeline("/transform a | /transform b")
        XCTAssertEqual(pipeline.steps.count, 2)
        XCTAssertEqual(pipeline.steps[1].words.map(\.value), ["/transform", "b"])
        for source in ["/| transform", "/transform |", "/transform || transform"] {
            XCTAssertThrowsError(try CommandParser.parse(source)) { error in
                guard case .emptyStep = error as? CommandIssue else { return XCTFail("应拒绝空步骤") }
            }
        }
        XCTAssertThrowsError(try CommandParser.parse("/x > y")) {
            XCTAssertEqual($0 as? CommandIssue, .unsupportedOperator(">", .init(offset: 3, length: 1)))
        }
    }

    func testAdjacentQuotedFragmentsPreserveQuoteBoundaryForBinding() throws {
        let words = try CommandExamples.pipeline(#"/transform --body="a b" plain'字面' "@current""#).steps[0].words
        XCTAssertEqual(words.map(\.value), ["transform", "--body=a b", "plain字面", "@current"])
        XCTAssertEqual(words[1].fragments.map(\.value), ["--body=", "a b"])
        XCTAssertEqual(words[1].fragments.map(\.quoting), [.unquoted, .double])
        XCTAssertTrue(words[3].isQuoted)
    }
}

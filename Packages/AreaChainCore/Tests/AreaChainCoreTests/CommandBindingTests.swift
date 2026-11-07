import ApplicationCore
import XCTest

final class CommandBindingTests: XCTestCase {
    func testBooleanSpaceValueEqualsValueAndOmissionRespectPositionals() throws {
        let registration = CommandExamples.registration(parameters: [
            .init(key: "flag", type: .boolean), .init(key: "body", type: .text, required: true, positional: true)
        ])
        for (source, flag, body) in [("/transform --flag false 内容", false, "内容"),
                                     ("/transform --flag=false 内容", false, "内容"),
                                     ("/transform --flag true 内容", true, "内容"),
                                     ("/transform --flag 内容", true, "内容"),
                                     ("/transform --flag -- false", true, "false")] {
            let result = try CommandBinder.bind(CommandExamples.pipeline(source), registrations: [registration])
            XCTAssertEqual(result.steps[0].parameters["flag"], [.boolean(flag)])
            XCTAssertEqual(result.steps[0].parameters["body"], [.text(body)])
        }
    }

    func testDuplicateActionAliasesOrParameterKeysDoNotUseFirstMatch() throws {
        let base = CommandExamples.registration(parameters: [])
        let aliasCollision = CommandRegistration(contract: .init(id: "test.other", version: 1), syntax: base.syntax)
        let duplicateKey = CommandExamples.registration(parameters: [.init(key: "body", type: .text), .init(key: "body", type: .boolean)])
        for registrations in [[base, base], [base, aliasCollision], [duplicateKey]] {
            XCTAssertThrowsError(try CommandBinder.bind(CommandExamples.pipeline("/transform"), registrations: registrations)) {
                guard case .invalidRegistration = $0 as? CommandIssue else { return XCTFail("冲突声明必须阻断") }
            }
        }
    }

    func testGenericDeclarationBindsTextBooleanAndMultipleValuesWithoutActionSwitch() throws {
        let registration = CommandExamples.registration(parameters: [
            .init(key: "body", type: .text, required: true, positional: true),
            .init(key: "flag", type: .boolean), .init(key: "tag", type: .text, multiple: true)
        ])
        let syntax = try CommandExamples.pipeline(#"/transform "" --flag --tag=a --tag '中文 | /task complete'"#)
        let result = try CommandBinder.bind(syntax, registrations: [registration])
        XCTAssertEqual(result.steps[0].registration.contract.id, "test.transform")
        XCTAssertEqual(result.steps[0].parameters["body"], [.text("")])
        XCTAssertEqual(result.steps[0].parameters["flag"], [.boolean(true)])
        XCTAssertEqual(result.steps[0].parameters["tag"], [.text("a"), .text("中文 | /task complete")])
    }

    func testDoubleDashStopsOptionsButKeepsPipelineAndLiteralValues() throws {
        let registration = CommandExamples.registration(parameters: [.init(key: "body", type: .text, required: true, positional: true)])
        let syntax = try CommandExamples.pipeline("/transform -- --flag | transform -- --other")
        let result = try CommandBinder.bind(syntax, registrations: [registration])
        XCTAssertEqual(result.steps.count, 2)
        XCTAssertEqual(result.steps[0].parameters["body"], [.text("--flag")])
        XCTAssertEqual(result.steps[1].parameters["body"], [.text("--other")])
    }

    func testUnknownDuplicateMissingAndInvalidOptionsAreRejected() throws {
        let registration = CommandExamples.registration(parameters: [
            .init(key: "flag", type: .boolean), .init(key: "count", type: .unsignedInteger),
            .init(key: "mode", type: .choice(["one", "many"]))
        ])
        for source in ["/transform --unknown", "/transform --flag --flag=false", "/transform --count", "/transform --count=-1",
                       "/transform --count=18446744073709551616", "/transform --mode=other", "/transform --flag=yes"] {
            XCTAssertThrowsError(try CommandBinder.bind(CommandExamples.pipeline(source), registrations: [registration]))
        }
        let duplicate = try CommandExamples.pipeline("/transform --count=1 --count 2")
        XCTAssertThrowsError(try CommandBinder.bind(duplicate, registrations: [registration])) { error in
            guard case .duplicateParameter("count", _) = error as? CommandIssue else { return XCTFail("不能后值覆盖") }
        }
    }

    func testWholePipelineIsBoundBeforePortTypeChecking() throws {
        let registrations = [CommandExamples.registration(parameters: [], input: .text, output: .completionPreview)]
        XCTAssertThrowsError(try CommandBinder.bind(CommandExamples.pipeline("/transform | transform"), registrations: registrations)) {
            XCTAssertEqual($0 as? CommandIssue, .pipelineTypeMismatch(step: 1))
        }
        XCTAssertThrowsError(try CommandBinder.bind(CommandExamples.pipeline("/transform | transform --bad"), registrations: registrations)) {
            guard case .unknownOption("bad", _) = $0 as? CommandIssue else { return XCTFail("第二步先完整绑定") }
        }
    }

    func testRegistryDrivesAliasesAndRejectsUnknownOrQuotedCommandNames() throws {
        let members = CompletionActionCatalog.commands
        let bound = try CommandBinder.bind(CommandExamples.pipeline("/事项 完成 --target @selected"), registrations: members)
        XCTAssertEqual(bound.steps[0].registration.contract, CompleteOccurrencesAction.definition.contract)
        for source in ["/unknown complete", #"/"task" complete @selected"#, "//task complete @selected"] {
            XCTAssertThrowsError(try CommandBinder.bind(CommandExamples.pipeline(source), registrations: members))
        }
    }

    func testQuotedInlineContextValueKeepsLiteralBoundary() throws {
        let result = try CommandBinder.bind(CommandExamples.pipeline(#"/task complete --target="@current""#),
                                             registrations: CompletionActionCatalog.commands)
        guard case .target(let word) = result.steps[0].parameters["target"]?.first else { return XCTFail("目标应类型化") }
        XCTAssertEqual(word.value, "@current")
        XCTAssertTrue(word.isQuoted)
    }
}

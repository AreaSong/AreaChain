import ApplicationCore
import CoreContracts
import Domain
import XCTest

/// 普通 import 与独立 swiftc 有效夹具共同守住宿主可调用性，不用 @testable 掩盖访问级别。
final class PublicCommandTargetResolverTests: XCTestCase {
    func testPublicResolverPreservesQuotedNamesAndUnquotedContextMarkers() throws {
        let members = try DomainExamples.members(3)
        let definitions = try [CommandExamples.definition("正常事项", object: members[0].reference.task),
                               CommandExamples.definition("@selected", object: members[1].reference.task),
                               CommandExamples.definition("@current", object: members[2].reference.task)]
        let resolver = try CommandTargetResolver(snapshot: DomainExamples.hierarchy(members),
            context: .init(definitions: definitions, current: [.occurrence(members[0])], selected: [.occurrence(members[0])]))
        for marker in ["@selected", "@current"] {
            XCTAssertEqual(try frozen(resolver, target: marker), [members[0]])
        }
        XCTAssertEqual(try frozen(resolver, target: "\"@selected\""), [members[1]])
        XCTAssertEqual(try frozen(resolver, target: "'@current'"), [members[2]])
    }

    func testPublicResolverDistinguishesExplicitReferencesFromQuotedSameName() throws {
        let members = try DomainExamples.members(3)
        let actual = try DomainExamples.definition(object: members[0].reference.task)
        let occurrence = CommandExamples.reference(members[0]), object = CommandExamples.object(actual)
        let definitions = try [actual, CommandExamples.definition(occurrence, object: members[1].reference.task),
                               CommandExamples.definition(object, object: members[2].reference.task)]
        let resolver = try CommandTargetResolver(snapshot: DomainExamples.hierarchy(members), context: .init(definitions: definitions))
        XCTAssertEqual(try frozen(resolver, target: occurrence), [members[0]])
        XCTAssertEqual(try frozen(resolver, target: object), [members[0]])
        XCTAssertEqual(try frozen(resolver, target: "\"\(occurrence)\""), [members[1]])
        XCTAssertEqual(try frozen(resolver, target: "\"\(object)\""), [members[2]])
    }

    func testMalformedWrongLibraryAndMissingContextDoNotFallBackToLiteralTitles() throws {
        let members = try DomainExamples.members(3)
        let wrongLibrary = LibraryID.fresh()
        let wrong = "id:\(wrongLibrary.rawValue.uuidString)/\(members[0].reference.task.object.rawValue.uuidString)"
        let definitions = try [CommandExamples.definition("occ:bad", object: members[0].reference.task),
                               CommandExamples.definition(wrong, object: members[1].reference.task),
                               CommandExamples.definition("@selected", object: members[2].reference.task)]
        let resolver = try CommandTargetResolver(snapshot: DomainExamples.hierarchy(members), context: .init(definitions: definitions))
        XCTAssertThrowsError(try resolver.resolve(word("occ:bad"))) { XCTAssertEqual($0 as? CommandIssue, .invalidReference("occ:bad")) }
        XCTAssertThrowsError(try resolver.resolve(word(wrong))) {
            XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: DomainExamples.scope.library, actual: wrongLibrary))
        }
        XCTAssertThrowsError(try resolver.resolve(word("@selected"))) { XCTAssertEqual($0 as? CommandIssue, .missingContext("@selected")) }
        XCTAssertEqual(try frozen(resolver, target: "'occ:bad'"), [members[0]])
        XCTAssertEqual(try frozen(resolver, target: "'\(wrong)'"), [members[1]])
        XCTAssertEqual(try frozen(resolver, target: "'@selected'"), [members[2]])
    }

    func testResolvedContextRemainsCandidateAndRequiresDomainScopeValidation() throws {
        let local = try DomainExamples.occurrence()
        let foreignObject = ObjectRef(library: .fresh(), object: .fresh())
        let foreign = try DomainExamples.occurrence(object: foreignObject)
        let snapshot = try DomainExamples.hierarchy([local], coverage: .incomplete)
        let resolver = CommandTargetResolver(snapshot: snapshot,
            context: .init(definitions: [], selected: [.occurrence(foreign)]))
        let candidates = try resolver.resolve(word("@selected"))
        XCTAssertEqual(candidates, [.occurrence(foreign)])
        XCTAssertThrowsError(try FrozenOccurrenceSelection.freeze(candidates, in: snapshot.scope)) {
            XCTAssertEqual($0 as? ContractViolation,
                           .libraryMismatch(expected: DomainExamples.scope.library, actual: foreignObject.library))
        }
        XCTAssertEqual(snapshot.coverage, .incomplete)
    }

    private func word(_ target: String) throws -> CommandWord {
        let pipeline = try CommandExamples.pipeline("/task complete " + target)
        let bound = try CommandBinder.bind(pipeline, registrations: CompletionActionCatalog.commands)
        guard let value = bound.steps.first?.parameters["target"]?.first, case .target(let word) = value else {
            throw CommandIssue.missingParameter("target")
        }
        return word
    }

    private func frozen(_ resolver: CommandTargetResolver, target: String) throws -> [TaskOccurrence] {
        try FrozenOccurrenceSelection.freeze(resolver.resolve(word(target)), in: DomainExamples.scope).targets
    }
}

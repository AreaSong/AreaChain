import ApplicationCore
import CoreContracts
import Domain
import XCTest

enum CommandExamples {
    static func pipeline(_ source: String) throws -> CommandPipeline {
        let document = try CommandParser.parse(source)
        guard case .command(let pipeline) = document else { throw CommandIssue.missingParameter("command") }
        return pipeline
    }

    static func reference(_ occurrence: TaskOccurrence) -> String {
        "occ:\(occurrence.reference.task.library.rawValue.uuidString)/\(occurrence.reference.task.object.rawValue.uuidString)/\(occurrence.reference.occurrence.rawValue.uuidString)"
    }

    static func object(_ definition: TaskDefinition) -> String {
        "id:\(definition.reference.object.library.rawValue.uuidString)/\(definition.reference.object.object.rawValue.uuidString)"
    }

    static func service(_ snapshot: OccurrenceHierarchy, context: CommandTargetContext? = nil,
                        expected: ObjectRevision = DomainExamples.taskRevision) throws -> TextCommandPreparer {
        let definitions = try snapshot.members.map { try DomainExamples.definition(object: $0.reference.task) }
        let proposal = try ApplicationExamples.proposal(snapshot.members)
        return TextCommandPreparer(completion: .init(snapshot: snapshot),
            targets: context ?? .init(definitions: definitions),
            values: .init(expectedMembershipRevision: expected, revisionCandidates: proposal.edits, fact: proposal.fact))
    }

    static func prepared(_ source: String, using service: TextCommandPreparer,
                         file: StaticString = #filePath, line: UInt = #line) throws -> PreparedTextCommand {
        let result = service.prepare(source)
        let plan: PreparedTextCommand?
        if case .prepared(let value) = result { plan = value } else { plan = nil }
        return try XCTUnwrap(plan, "预期文本准备成功：\(result)", file: file, line: line)
    }

    static func definition(_ title: String, object: ObjectRef = ContractExamples.task) throws -> TaskDefinition {
        try TaskDefinition(reference: .init(object: object, revision: DomainExamples.taskRevision), title: title, kind: .oneTime)
    }

    static func registration(parameters: [CommandParameter], input: CommandPortType = .text,
                             output: CommandPortType = .text) -> CommandRegistration {
        .init(contract: .init(id: "test.transform", version: 4),
              syntax: .init(paths: [["transform"]], parameters: parameters, input: input, output: output))
    }
}

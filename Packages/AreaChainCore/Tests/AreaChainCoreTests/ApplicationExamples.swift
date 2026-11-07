import ApplicationCore
import CoreContracts
import Domain
import XCTest

enum ApplicationExamples {
    static func proposal(_ targets: [TaskOccurrence], at time: Double = 500) throws -> CompletionProposal {
        try CompletionProposal(edits: targets.filter { $0.state == .pending || $0.state == .inProgress }.map {
            .init(target: $0.reference, newRevision: DomainExamples.nextRevision)
        }, fact: DomainExamples.fact(time))
    }

    static func input(_ targets: [TaskOccurrence], extent: CompletionSelectionExtent = .explicitTargets,
                      revision: ObjectRevision = DomainExamples.taskRevision) throws -> CompleteOccurrencesInput {
        try CompleteOccurrencesInput(candidates: targets.map(TaskTargetCandidate.occurrence), extent: extent,
                                     expectedMembershipRevision: revision, proposal: proposal(targets))
    }

    static func group(_ root: TaskOccurrence, targets: [TaskOccurrence]) throws -> CompleteGroupInput {
        try CompleteGroupInput(root: .occurrence(root), expectedMembershipRevision: DomainExamples.taskRevision,
                               proposal: proposal(targets))
    }

    static func prepared<Plan>(_ preparation: Preparation<Plan>, file: StaticString = #filePath,
                               line: UInt = #line) throws -> Plan {
        let plan: Plan?
        if case .prepared(let value) = preparation { plan = value } else { plan = nil }
        return try XCTUnwrap(plan, "预期准备成功：\(preparation)", file: file, line: line)
    }
}

/// 两种模拟入口独立映射不同输入形状；不是文本解析器，也不代表现有 App 已接入。
enum CommandPreparationFixture {
    struct Complete {
        let action: ActionContract
        let operands: [TaskTargetCandidate]
        let extent: CompletionSelectionExtent
        let revision: ObjectRevision
        let proposal: CompletionProposal

        var draft: CompletionDraft {
            .occurrences(.init(input: .init(candidates: operands, extent: extent,
                expectedMembershipRevision: revision, proposal: proposal), contract: action))
        }
    }

    struct CompleteGroup {
        let rootOperand: TaskTargetCandidate
        let revision: ObjectRevision
        let proposal: CompletionProposal

        var draft: CompletionDraft {
            .group(.init(input: .init(root: rootOperand, expectedMembershipRevision: revision, proposal: proposal)))
        }
    }
}

enum ButtonPreparationFixture {
    static func selected(_ rows: [TaskOccurrence], proposal: CompletionProposal) -> CompletionDraft {
        .occurrences(.init(input: .init(candidates: rows.map(TaskTargetCandidate.occurrence), extent: .explicitTargets,
            expectedMembershipRevision: DomainExamples.taskRevision, proposal: proposal)))
    }

    static func group(_ row: TaskOccurrence, proposal: CompletionProposal) -> CompletionDraft {
        .group(.init(input: .init(root: .occurrence(row), expectedMembershipRevision: DomainExamples.taskRevision,
                                 proposal: proposal)))
    }
}

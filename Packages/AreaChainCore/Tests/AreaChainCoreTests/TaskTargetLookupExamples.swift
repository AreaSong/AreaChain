import ApplicationCore
import CoreContracts
import Domain
import LocalData

/// 只生成合成库内容；目标读取不借助任何界面页或可变 UI 索引。
enum TaskTargetLookupExamples {
    static func seed(_ store: TemporaryTaskStore, count: Int) throws -> [TaskAggregateSnapshot] {
        try (0..<count).map { index in
            let snapshot = try TaskAggregateExamples.snapshot(index, title: "Task \(index)")
            try store.createTask(snapshot.definition, occurrence: snapshot.occurrence)
            try store.fixtureCreateDocument(snapshot.document)
            return snapshot
        }
    }

    static func word(_ source: String) throws -> CommandWord {
        let syntax = try CommandExamples.pipeline("/task complete " + source)
        let bound = try CommandBinder.bind(syntax, registrations: CompletionActionCatalog.commands)
        guard let value = bound.steps.first?.parameters["target"]?.first, case .target(let word) = value else {
            throw CommandIssue.missingParameter("target")
        }
        return word
    }

    static func read(_ source: String, from store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        switch try CommandTargetResolver.classify(word(source), in: DomainExamples.scope) {
        case .lookup(let query): return try store.readTarget(query)
        case .current, .selected: throw CommandIssue.missingContext(source)
        }
    }
}

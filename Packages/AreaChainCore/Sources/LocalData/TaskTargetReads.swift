import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore {
    func validateTargetScope(_ lookup: TaskTargetLookup) throws {
        switch lookup {
        case .occurrence(let reference): try validate(reference.task)
        case .definition(let reference): try validate(reference)
        case .name: break
        }
    }

    func targetAggregate(_ lookup: TaskTargetLookup, in db: Database) throws -> TaskAggregateSnapshot {
        switch lookup {
        case .occurrence(let reference):
            guard let value = try aggregate(reference, in: db), !value.definition.isRecycled else { throw TaskTargetLookupError.missingTarget }
            if value.occurrence.recurrence != nil, !value.occurrence.isProtectedFromRecurrenceChanges {
                throw TaskTargetLookupError.missingTarget
            }
            _ = try FrozenOccurrenceSelection.freeze([.occurrence(value.occurrence)], in: scope)
            return value
        case .definition(let reference):
            guard let definition = try definition(reference, in: db), !definition.isRecycled else { throw TaskTargetLookupError.missingTarget }
            return try aggregateForDefinition(definition, in: db)
        case .name(let name):
            guard let definition = try uniqueDefinition(named: name, in: db) else { throw TaskTargetLookupError.missingTarget }
            return try aggregateForDefinition(definition, in: db)
        }
    }

    func uniqueDefinition(named name: String, recycled: Bool = false, in db: Database) throws -> TaskDefinition? {
        let cursor = try Row.fetchCursor(db, sql: "SELECT library, object FROM tasks WHERE library = ? AND recycled=? ORDER BY object",
                                         arguments: [scope.library.rawValue.uuidString, recycled ? 1 : 0])
        var match: TaskDefinition?
        while let row = try cursor.next() {
            let object = try targetDefinitionReference(row)
            guard let definition = try definition(object, in: db) else { throw TaskPersistenceError.corruptRecord }
            // 沿用公共解析器的名称比较，不用 SQL LIKE/collation 改写字符或大小写语义。
            if definition.title == name {
                guard match == nil else { throw TaskTargetLookupError.ambiguousName }
                match = definition
            }
        }
        return match
    }

    func definitionContent(_ reference: ObjectRef, in db: Database) throws -> TaskDefinitionContent? {
        guard let definition = try definition(reference, in: db) else { return nil }
        guard let document = try document(.init(object: reference, kind: .taskDescription), in: db) else {
            throw TaskAggregateError.incompleteAggregate
        }
        return try .init(definition: definition, document: document)
    }

    func definitionContent(_ lookup: TaskTargetLookup, in db: Database) throws -> TaskDefinitionContent {
        let object: ObjectRef?
        switch lookup {
        case .definition(let value): object = value
        case .name(let name): object = try uniqueDefinition(named: name, in: db)?.reference.object
        case .occurrence:
            return try targetAggregate(lookup, in: db).sharedDefinitionContent
        }
        guard let object, let value = try definitionContent(object, in: db), !value.definition.isRecycled else { throw TaskTargetLookupError.missingTarget }
        return value
    }

    func taskDefinitionPage(limit: Int, after: TaskDefinitionCursor?, recycled: Bool = false, in db: Database) throws -> TaskDefinitionPage {
        let stamp = try listReadStamp(in: db)
        if let after {
            try validate(after.after)
            guard after.stamp == stamp, after.recycled == recycled else { throw TaskPlanDayQueryError.staleCursor }
        }
        let (sql, arguments) = taskDefinitionOrdering(after: after?.after, recycled: recycled)
        let rows = try Row.fetchAll(db, sql: sql + " LIMIT ?", arguments: arguments + [limit + 1])
        let items = try rows.prefix(limit).map(taskDefinitionCandidate)
        guard try listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
        let next = rows.count > limit ? items.last.map { TaskDefinitionCursor(after: $0.definition.reference.object, stamp: stamp, recycled: recycled) } : nil
        return .init(items: items, next: next)
    }

    func taskDefinitionOrdering(after: ObjectRef?, recycled: Bool) -> (String, StatementArguments) {
        let sql = """
            SELECT t.library,t.object,t.revision,t.payload,t.recycled,d.revision AS content_revision
            FROM tasks t JOIN documents d ON d.library=t.library AND d.object=t.object AND d.kind='taskDescription'
            WHERE t.library=? AND t.recycled=? AND t.object>? ORDER BY t.object
            """
        return (sql, [scope.library.rawValue.uuidString, recycled ? 1 : 0, after?.object.rawValue.uuidString ?? ""])
    }

    func taskDefinitionCandidate(_ row: Row) throws -> TaskDefinitionPage.Candidate {
        let reference = try targetDefinitionReference(row)
        return try .init(definition: TaskStoreRowValidation.definition(row, reference: reference),
            content: .init(object: reference, contentRevision: .init(validating: row["content_revision"])))
    }

    func aggregateForDefinition(_ definition: TaskDefinition, in db: Database) throws -> TaskAggregateSnapshot {
        let reference = definition.reference.object
        guard definition.kind == .oneTime else { throw TaskTargetLookupError.ambiguousDefinition }
        // 两个不同执行足以证明歧义；绝不能 LIMIT 1 后把首项当作唯一执行。
        let rows = try Row.fetchAll(db, sql: "SELECT task, occurrence FROM occurrences WHERE library = ? AND task = ? ORDER BY occurrence LIMIT 2",
                                    arguments: [scope.library.rawValue.uuidString, reference.object.rawValue.uuidString])
        guard !rows.isEmpty else { throw TaskTargetLookupError.missingTarget }
        guard rows.count == 1 else { throw TaskTargetLookupError.ambiguousDefinition }
        let occurrence = try occurrenceReference(rows[0])
        guard let value = try aggregate(occurrence, in: db) else { throw TaskPersistenceError.corruptRecord }
        let frozen = try FrozenOccurrenceSelection.freeze([.definition(definition, occurrences: [value.occurrence])], in: scope)
        guard frozen.targets.count == 1 else { throw TaskTargetLookupError.ambiguousDefinition }
        return value
    }

    private func targetDefinitionReference(_ row: Row) throws -> ObjectRef {
        guard let library = UUID(uuidString: row["library"]), let object = UUID(uuidString: row["object"]),
              library.uuidString == row["library"] as String, object.uuidString == row["object"] as String else {
            throw TaskPersistenceError.corruptRecord
        }
        return .init(library: .init(rawValue: library), object: .init(rawValue: object))
    }
}

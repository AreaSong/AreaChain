import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore {
    func recordMetadata(_ reference: ObjectRef, in db: Database) throws -> RecordMetadata? {
        try TaskStoreSchema.validateScope(db, scope: scope)
        let kind = try objectKind(reference, in: db)
        if let kind, kind != "record" { throw DocumentPersistenceError.wrongOwnerKind }
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM records WHERE library=? AND object=?",
            arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString]) else {
            guard kind == nil else { throw TaskPersistenceError.corruptRecord }; return nil
        }
        guard kind == "record" else { throw TaskPersistenceError.corruptRecord }
        return try RecordStoreValidation.metadata(row, scope: scope)
    }

    func recordAggregate(_ reference: ObjectRef, in db: Database) throws -> RecordAggregateSnapshot? {
        guard let metadata = try recordMetadata(reference, in: db) else { return nil }
        guard let document = try document(.init(object: reference, kind: .record), in: db) else { throw TaskPersistenceError.corruptRecord }
        return try .init(metadata: metadata, document: document)
    }

    func recordTarget(_ lookup: RecordTargetLookup, in db: Database) throws -> RecordAggregateSnapshot {
        switch lookup {
        case .reference(let reference):
            try validate(reference)
            guard let value = try recordAggregate(reference, in: db) else { throw TaskTargetLookupError.missingTarget }; return value
        case .name(let name):
            let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM records WHERE library=? ORDER BY object",
                                            arguments: [scope.library.rawValue.uuidString])
            var found: RecordMetadata?
            while let row = try cursor.next() {
                let metadata = try RecordStoreValidation.metadata(row, scope: scope)
                if metadata.title == name {
                    guard found == nil else { throw TaskTargetLookupError.ambiguousName }; found = metadata
                }
            }
            guard let found, let result = try recordAggregate(found.reference.object, in: db) else {
                throw TaskTargetLookupError.missingTarget
            }
            return result
        }
    }

    func recordPage(limit: Int, after: RecordListCursor?, in db: Database) throws -> RecordPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after { try validate(after.object) }
        var sql = "SELECT * FROM records WHERE library=?"
        var arguments: StatementArguments = [scope.library.rawValue.uuidString]
        if let after {
            sql += " AND (created_at < ? OR (created_at = ? AND object > ?))"
            let instant = after.createdAt.value.timeIntervalSinceReferenceDate
            arguments += [instant, instant, after.object.object.rawValue.uuidString]
        }
        sql += " ORDER BY created_at DESC, object LIMIT ?"; arguments += [limit + 1]
        let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
        let items = try rows.prefix(limit).map { row -> RecordAggregateSnapshot in
            let metadata = try RecordStoreValidation.metadata(row, scope: scope)
            guard let value = try recordAggregate(metadata.reference.object, in: db) else { throw TaskPersistenceError.corruptRecord }; return value
        }
        let next = rows.count > limit ? items.last.map { RecordListCursor(createdAt: $0.metadata.createdAt, object: $0.metadata.reference.object) } : nil
        return .init(items: items, next: next)
    }
}

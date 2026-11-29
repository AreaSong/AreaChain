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
        return try recordAggregate(metadata, in: db)
    }

    func activeRecordAggregate(_ reference: ObjectRef, in db: Database) throws -> RecordAggregateSnapshot? {
        guard let metadata = try recordMetadata(reference, in: db), !metadata.isRecycled else { return nil }
        return try recordAggregate(metadata, in: db)
    }

    private func recordAggregate(_ metadata: RecordMetadata, in db: Database) throws -> RecordAggregateSnapshot {
        let reference = metadata.reference.object
        guard let document = try document(.init(object: reference, kind: .record), in: db) else {
            throw TaskPersistenceError.corruptRecord
        }
        return try .init(metadata: metadata, document: document)
    }

    func recordTarget(_ lookup: RecordTargetLookup, recycled: Bool = false, in db: Database) throws -> RecordAggregateSnapshot {
        switch lookup {
        case .reference(let reference):
            try validate(reference)
            guard let metadata = try recordMetadata(reference, in: db), metadata.isRecycled == recycled else {
                throw TaskTargetLookupError.missingTarget
            }
            return try recordAggregate(metadata, in: db)
        case .name(let name):
            let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM records WHERE library=? AND recycled=? ORDER BY object",
                                            arguments: [scope.library.rawValue.uuidString, recycled])
            var found: RecordMetadata?
            while let row = try cursor.next() {
                let metadata = try RecordStoreValidation.metadata(row, scope: scope)
                if metadata.title == name {
                    guard found == nil else { throw TaskTargetLookupError.ambiguousName }; found = metadata
                }
            }
            guard let found else { throw TaskTargetLookupError.missingTarget }
            return try recordAggregate(found, in: db)
        }
    }

    func recordPage(limit: Int, after: RecordListCursor?, recycled: Bool = false, in db: Database) throws -> RecordPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after { try validate(after.object) }
        var (sql, arguments) = recordOrdering(after: after, recycled: recycled)
        sql += " LIMIT ?"; arguments += [limit + 1]
        let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
        let items = try rows.prefix(limit).map { row -> RecordAggregateSnapshot in
            let metadata = try RecordStoreValidation.metadata(row, scope: scope)
            return try recordAggregate(metadata, in: db)
        }
        let next = rows.count > limit ? items.last.map { recordCursor($0.metadata) } : nil
        return .init(items: items, next: next)
    }

    func recordDayPage(_ day: CivilDate, limit: Int, after: RecordDayListCursor?, in db: Database) throws -> RecordDayPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after {
            try validate(after.position.object)
            guard after.day == day else { throw RecordDayQueryError.cursorMismatch }
        }
        // 在首次读取页内容之前取连接观察值，避免给旧快照打上后来提交的版本。
        let stamp = try listReadStamp(in: db)
        if let after, after.stamp != stamp { throw RecordDayQueryError.staleCursor }
        try validateAggregateRead(db)
        let matches = try recordMetadata(on: day, maximum: limit + 1, after: after?.position, in: db)
        let items = try matches.prefix(limit).map { try recordAggregate($0, in: db) }
        guard try listReadStamp(in: db) == stamp else { throw RecordDayQueryError.staleCursor }
        let next = matches.count > limit ? items.last.map {
            RecordDayListCursor(day: day, position: recordCursor($0.metadata), stamp: stamp)
        } : nil
        return .init(items: items, next: next)
    }

    private func recordMetadata(on day: CivilDate, maximum: Int, after: RecordListCursor?, in db: Database) throws -> [RecordMetadata] {
        let (sql, arguments) = recordOrdering(after: after)
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        var matches: [RecordMetadata] = []
        while matches.count < maximum, let row = try rows.next() {
            let metadata = try RecordStoreValidation.metadata(row, scope: scope)
            if metadata.day == day { matches.append(metadata) }
        }
        return matches
    }

    private func recordCursor(_ metadata: RecordMetadata) -> RecordListCursor {
        .init(createdAt: metadata.createdAt, object: metadata.reference.object)
    }

    private func recordOrdering(after: RecordListCursor?, recycled: Bool = false) -> (String, StatementArguments) {
        var sql = "SELECT * FROM records WHERE library=? AND recycled=?"
        var arguments: StatementArguments = [scope.library.rawValue.uuidString, recycled]
        if let after {
            sql += " AND (created_at < ? OR (created_at = ? AND object > ?))"
            let instant = after.createdAt.value.timeIntervalSinceReferenceDate
            arguments += [instant, instant, after.object.object.rawValue.uuidString]
        }
        return (sql + " ORDER BY created_at DESC, object", arguments)
    }
}

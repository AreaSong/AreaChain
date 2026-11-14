import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum LocalRequestKind: String { case task, record, resource, ocr }

/// 本地业务共用身份键和结果表；这里只分派已知编码，不提供任意事务或运行时框架。
enum LocalRequestLedger {
    static func kind(_ reference: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
        guard let text = try String.fetchOne(db, sql: "SELECT kind FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) else {
            return nil
        }
        guard let value = LocalRequestKind(rawValue: text) else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    static func validateAll(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM requests")
        while let row = try cursor.next() {
            try cancellation?.check()
            switch row["kind"] as String {
            case "task": _ = try TaskRequestRecord(row: row, scope: scope)
            case "record": _ = try RecordRequestRecord(row: row, scope: scope)
            case "resource":
                let record = try ResourceRequestRecord(row: row, scope: scope)
                try ResourceStoreValidation.validateHistory(record, in: db, scope: scope)
            case "ocr":
                let record = try OCRRequestRecord(row: row, scope: scope)
                try OCRStoreValidation.validateHistory(record, in: db, scope: scope)
            default: throw TaskPersistenceError.corruptRecord
            }
        }
    }
}

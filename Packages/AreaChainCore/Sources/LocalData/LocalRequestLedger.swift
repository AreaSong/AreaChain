import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding
import Foundation

enum LocalRequestKind: String { case task, record, resource, ocr }

/// 本地业务共用身份键和结果表；这里只分派已知编码，不提供任意事务或运行时框架。
enum LocalRequestLedger {
    static func clipboardRecordReserves(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM clipboard_records WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil
    }
    static func kind(_ reference: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
        if let recorded = try recordedKind(reference, in: db) { return recorded }
        if try Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) != nil {
            return .resource
        }
        if try Row.fetchOne(db, sql: "SELECT 1 FROM clipboard_records WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) != nil {
            return .record
        }
        return nil
    }
    static func acceptsRecord(_ request: LocalRecordRequest, in db: Database) throws -> Bool {
        if let kind = try kind(request.reference, in: db), kind != .record { return false }
        let encoded = try RecordSnapshotCoding.encode(request)
        if let binding = try ClipboardRecordJournal.read(request.reference, in: db, scope: .init(library: request.reference.library)),
           try RecordSnapshotCoding.encode(binding.input.request) != encoded { return false }
        if case .create(let value) = request.mutation,
           let row = try Row.fetchOne(db, sql: "SELECT * FROM clipboard_records WHERE library=? AND object=?",
                arguments: [request.reference.library.rawValue.uuidString, value.metadata.reference.object.object.rawValue.uuidString]) {
            let reserved = try ClipboardRecordJournal(row: row, scope: .init(library: request.reference.library))
            return try RecordSnapshotCoding.encode(reserved.input.request) == encoded
        }
        return true
    }
    static func acceptsResource(_ request: LocalResourceRequest, in db: Database) throws -> Bool {
        if let kind = try kind(request.reference, in: db), kind != .resource { return false }
        let encoded = try ResourceSnapshotCoding.encode(request)
        if let row = try Row.fetchOne(db, sql: "SELECT payload FROM resource_outputs WHERE library=? AND invocation=? AND request=?",
            arguments: [request.reference.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString,
                request.reference.request.rawValue.uuidString]), row["payload"] as Data != encoded { return false }
        let content: ResourceContentVersion
        switch request.mutation {
        case .create(let value): content = value.content
        case .edit(let value): content = value.content
        }
        let output = content.reference
        let arguments: StatementArguments = [output.object.library.rawValue.uuidString, output.object.object.rawValue.uuidString,
            output.contentRevision.rawValue.uuidString]
        // 已登记的不可变版本仍由ResourceStoreWrites核descriptor；元数据编辑不重新占用其生产者身份。
        if try Row.fetchOne(db, sql: "SELECT 1 FROM resource_versions WHERE library=? AND object=? AND revision=?", arguments: arguments) != nil { return true }
        if let row = try Row.fetchOne(db, sql: "SELECT payload FROM resource_outputs WHERE library=? AND object=? AND version=?", arguments: arguments) {
            return row["payload"] as Data == encoded
        }
        return true
    }
    static func recordedKind(_ reference: CommitRequestRef, in db: Database) throws -> LocalRequestKind? {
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

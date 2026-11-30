import CoreContracts
import Foundation
import GRDB
@testable import LocalData
import XCTest

enum AggregateWriteAuditOracle {
    static func audit(_ fixture: TaskStoreExamples) throws {
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? reader.close() }
        try reader.read { try TaskStoreSchema.validateAdmission($0, scope: DomainExamples.scope) }
    }

    static func recordFacts(_ fixture: TaskStoreExamples, commits: [CommitID: CommitRequestRef]) throws -> [String: [[DatabaseValue]]] {
        try facts(fixture, tables: ["records"], commits: commits)
    }

    static func taskFacts(_ fixture: TaskStoreExamples, commits: [CommitID: CommitRequestRef]) throws -> [String: [[DatabaseValue]]] {
        try facts(fixture, tables: ["tasks", "occurrences", "occurrence_revisions"], commits: commits)
    }

    private static func facts(_ fixture: TaskStoreExamples, tables: [String], commits: [CommitID: CommitRequestRef])
        throws -> [String: [[DatabaseValue]]] {
        let reader = try DatabaseQueue(path: fixture.url.path)
        defer { try? reader.close() }
        let names = tables + ["objects", "documents", "issued_content_revisions", "requests", "business_effects", "store_scope"]
        return try reader.read { db in
            try Dictionary(uniqueKeysWithValues: names.map { name in
                let rows = try Row.fetchAll(db, sql: "SELECT rowid AS sequence,* FROM " + name + " ORDER BY rowid")
                return (name, try rows.map { row in
                    try row.columnNames.map { try comparisonValue(row, column: $0, table: name, commits: commits) }
                })
            })
        }
    }

    private static func comparisonValue(_ row: Row, column: String, table: String,
                                        commits: [CommitID: CommitRequestRef]) throws -> DatabaseValue {
        if column == "commit_id", let value: String = row[column] {
            let uuid = try XCTUnwrap(UUID(uuidString: value))
            let ref = try XCTUnwrap(commits[.init(rawValue: uuid)])
            return ref.request.rawValue.uuidString.databaseValue
        }
        if column == "payload", table == "tasks" || table == "occurrences" {
            // 旧事项值编码只承诺实值。请求、规范正文及其历史仍按原始字节比较。
            let object = try JSONSerialization.jsonObject(with: row[column] as Data)
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).databaseValue
        }
        return row[column]
    }
}

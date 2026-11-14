import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import LocalData
import XCTest

final class ValidatedRejectionTraceTests: XCTestCase {
    private func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func testReopenedWriterAndAdmissionReallyAuditButStaleTransactionDoesNotRepeatGraphRead() throws {
        let fixture = try TaskStoreExamples()
        let first = try fixture.open()
        let original = try fixture.seed(first)
        let document = try DocumentPersistenceExamples.rich(DocumentExamples.record)
        try first.fixtureCreateDocument(document)
        try first.close()
        let trace = SQLAuditTrace()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, auditTrace: trace)
        defer { try? store.close() }
        let opened = trace.snapshot
        XCTAssertFalse(opened.truncated)
        let scans = opened.entries.filter { normalized($0.sql).contains("from documents d left join tasks t") }
        XCTAssertEqual(scans.filter { $0.role == .readOnlyAdmission }.count, 1)
        XCTAssertEqual(scans.filter { $0.role == .writer }.count, 1)
        XCTAssertEqual(store.auditSnapshot.admissionFullAudits, 1)
        XCTAssertEqual(store.auditSnapshot.initialFullAudits, 1)
        XCTAssertEqual(store.auditSnapshot.fullAudits, 0)
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        for _ in 0..<3 {
            XCTAssertThrowsError(try store.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(100))) {
                XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
            }
        }
        let finished = trace.snapshot
        XCTAssertFalse(finished.truncated)
        let statements = finished.entries.dropFirst(opened.entries.count).map { normalized($0.sql) }
        XCTAssertEqual(statements.filter { $0.contains("from documents d left join tasks t") }.count, 0)
        XCTAssertEqual(statements.filter { $0.contains("foreign_key_check") }.count, 0)
        XCTAssertEqual(statements.filter { $0 == "commit transaction" || $0 == "commit" }.count, 3)
        XCTAssertEqual(statements.filter { $0.hasPrefix("rollback") }.count, 0)
        XCTAssertTrue(store.auditSnapshot.hasCommittedRecord)
        let sql = finished.entries.map(\.sql).joined(separator: "\n")
        XCTAssertFalse(sql.contains("事项原文"))
        XCTAssertFalse(sql.contains(original.reference.task.object.rawValue.uuidString))
        XCTAssertFalse(sql.contains("literal"))
        XCTAssertEqual(try store.readDocument(document.owner), document)
    }
}

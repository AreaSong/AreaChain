import ApplicationCore
import CoreContracts
import CoreDataCandidate
import Domain
import Foundation
import GRDB
import LocalData

enum PersistenceEngine: CaseIterable { case grdb, coreData }

final class PersistenceLease: @unchecked Sendable {
    let port: any TaskPersistencePort
    private let finish: () throws -> Void

    init(port: any TaskPersistencePort, finish: @escaping () throws -> Void) { self.port = port; self.finish = finish }
    func close() throws { try finish() }
}

enum PersistenceContractExamples {
    static func open(_ engine: PersistenceEngine, at root: URL, scope: LibraryScope = DomainExamples.scope) throws -> PersistenceLease {
        switch engine {
        case .grdb:
            let store = try TemporaryTaskStore(temporaryRoot: root, scope: scope)
            return PersistenceLease(port: store, finish: store.close)
        case .coreData:
            let store = try TemporaryCoreDataTaskStore(temporaryRoot: root, scope: scope)
            return PersistenceLease(port: store, finish: store.close)
        }
    }

    static func timingValues() throws -> [TaskOccurrence] {
        let zone = try PlanningTimeZone("Asia/Shanghai")
        let date = try CivilDate(year: 2026, month: 11, day: 8)
        let small = try Instant(Date(timeIntervalSinceReferenceDate: 0.000000123456))
        let later = try Instant(Date(timeIntervalSinceReferenceDate: 0.000001234567))
        let plans: [OccurrencePlan] = [.unscheduled, .allDay(try .singleDay(date)),
            .point(.init(instant: small, timeZone: zone)), .interval(try .init(start: small, endExclusive: later, timeZone: zone))]
        return try plans.enumerated().map { index, plan in
            let definition = try definition(object: DomainExamples.numberedObject(index))
            let deadline: OccurrenceDeadline? = index == 0 ? nil : index == 1 ? .date(date, timeZone: zone) : .instant(later)
            return try TaskOccurrence(definition: definition, id: DomainExamples.occurrenceID, revision: DomainExamples.initialRevision,
                timing: .init(plan: plan, deadline: deadline, reminders: [small, later]))
        }
    }

    static func definition(object: ObjectRef = ContractExamples.task) throws -> TaskDefinition {
        try TaskDefinition(reference: .init(object: object, revision: DomainExamples.taskRevision),
            title: " 中文🙂\nLiteral /task complete | > // ", kind: .oneTime, allowsSkipping: true)
    }
}

final class PersistenceAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [Result<OccurrenceMutation, TaskPersistenceError>] = []
    func append(_ value: Result<OccurrenceMutation, TaskPersistenceError>) { lock.lock(); defer { lock.unlock() }; attempts.append(value) }
    func values() -> [Result<OccurrenceMutation, TaskPersistenceError>] { lock.lock(); defer { lock.unlock() }; return attempts }
}

/// 只对声明过的 GRDB 候选库取全量逻辑/主文件/WAL 证据，不解析 Core Data 私有表或复制活跃 WAL。
final class GRDBContractEvidence {
    struct State: Equatable {
        let schema: [Row]
        let scope: [Row]
        let tasks: [Row]
        let occurrences: [Row]
        let objects: [Row]
        let documents: [Row]
        let userVersion: Int?
        let main: Data
        let wal: Data?
    }

    private let connection: DatabaseQueue
    private let url: URL
    init(url: URL) throws {
        self.url = url
        var configuration = Configuration(); configuration.readonly = true
        connection = try DatabaseQueue(path: url.path, configuration: configuration)
    }
    func close() throws { try connection.close() }
    func state() throws -> State {
        try connection.read { db in
            let wal = URL(fileURLWithPath: url.path + "-wal")
            return try State(schema: Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"),
                scope: Row.fetchAll(db, sql: "SELECT * FROM store_scope ORDER BY library"),
                tasks: Row.fetchAll(db, sql: "SELECT * FROM tasks ORDER BY library, object"),
                occurrences: Row.fetchAll(db, sql: "SELECT * FROM occurrences ORDER BY library, task, occurrence"),
                objects: Row.fetchAll(db, sql: "SELECT * FROM objects ORDER BY library, object"),
                documents: Row.fetchAll(db, sql: "SELECT * FROM documents ORDER BY library, object"),
                userVersion: Int.fetchOne(db, sql: "PRAGMA user_version"), main: Data(contentsOf: url),
                wal: FileManager.default.fileExists(atPath: wal.path) ? Data(contentsOf: wal) : nil)
        }
    }
}

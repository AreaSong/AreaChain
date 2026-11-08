#if os(macOS)
import ApplicationCore
import Foundation
import GRDB

struct StorageExperimentRuntime: Encodable {
    let observation: String
    let sqliteVersion: String?
    let sourceID: String?
    let compileOptions: [String]?
    // 私有写连接未借出；独立读连接的同步/忙锁配置不能代表真实写连接。
    let writerPragmas: String = "notObserved"
}

extension StorageExperiment {
    static func observeRuntime(_ input: StorageExperimentInput, root: URL, evidence: inout StorageExperimentEvidence) throws {
        var configuration = Configuration()
        configuration.readonly = true
        let probe = try DatabaseQueue(path: root.appendingPathComponent("tasks.sqlite").path, configuration: configuration)
        defer { try? probe.close() }
        try probe.read { db in
            let journal = try String.fetchOne(db, sql: "PRAGMA journal_mode")
            guard journal == input.journal.rawValue else { throw TaskPersistenceError.unsupportedStore }
            evidence.actualJournal = journal
            if input.engine == .grdb {
                evidence.runtime = try .init(observation: "independentReadOnlyGRDBConnection",
                    sqliteVersion: String.fetchOne(db, sql: "SELECT sqlite_version()"),
                    sourceID: String.fetchOne(db, sql: "SELECT sqlite_source_id()"),
                    compileOptions: String.fetchAll(db, sql: "PRAGMA compile_options"))
            } else {
                // 文件持久模式可以只读观察，Core Data 内部链接的引擎身份不能由外部连接推断。
                evidence.runtime = .init(observation: "CoreDataInternalEngineUnknown", sqliteVersion: nil, sourceID: nil, compileOptions: nil)
            }
        }
    }
}
#endif

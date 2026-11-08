#if os(macOS)
import ApplicationCore
import CoreContracts
import Darwin
import Domain
import Foundation
import GRDB
import LocalData

/// 仅 macOS 合成临时库的进程故障探针；不被库或 App 依赖，不提供一般命令或 SQL 执行入口。
@main
enum TaskStoreProcessProbe {
    static func main() {
        do { try run() }
        catch {
            if error is StorageExperimentReportedFailure { exit(2) }
            let category: String
            switch error as? TaskPersistenceError {
            case .busy: category = "busy"
            case .staleRevision: category = "staleRevision"
            default: category = "probeFailure"
            }
            try? ProbeEvent(event: "rejected", category: category).emit()
            if category == "probeFailure" { exit(2) }
        }
    }

    private static func run() throws {
        let input = ProbeInput()
        let line = try input.line()
        let request = try JSONDecoder().decode(ProbeRequest.self, from: Data(line.utf8))
        guard request.format == 1 else { throw TaskPersistenceError.invalidOccurrence }
        if request.mode == .storageExperiment {
            guard let experiment = request.experiment else { throw TaskPersistenceError.invalidOccurrence }
            try StorageExperiment.run(experiment, root: URL(fileURLWithPath: request.root), library: .init(rawValue: request.library),
                                      busyMilliseconds: request.busyMilliseconds)
            return
        }
        guard request.format == 1, (0...3_000).contains(request.busyMilliseconds), request.factSeconds.isFinite,
              ["complete", "cancel"].contains(request.command) else { throw TaskPersistenceError.invalidOccurrence }
        let root = URL(fileURLWithPath: request.root, isDirectory: true)
        let scope = LibraryScope(library: .init(rawValue: request.library))
        let store = try TemporaryTaskStore(temporaryRoot: root, scope: scope,
            busyTimeout: Double(request.busyMilliseconds) / 1_000)
        defer { try? store.close() }
        let path = root.appendingPathComponent("tasks.sqlite").path
        try reportRuntime(path)
        try ProbeEvent(event: "ready", pid: getpid()).emit()
        try wait(for: "go", input: input)
        switch request.mode {
        case .cas, .commitAndWait:
            let reference = OccurrenceRef(task: .init(library: scope.library, object: .init(rawValue: request.task)),
                                          occurrence: .init(rawValue: request.occurrence))
            let time = try Instant(Date(timeIntervalSince1970: request.factSeconds))
            let result = try store.applyOccurrence(reference, command: request.command == "complete" ? .complete : .cancel,
                context: .init(expectedRevision: .init(rawValue: request.expectedRevision), newRevision: .init(rawValue: request.newRevision)),
                fact: .init(occurredAt: .known(time), recordedAt: time, source: .user))
            let value = result.occurrence
            let event: String
            if case .changed = result { event = "committed" } else { event = "noChange" }
            try ProbeEvent(event: event, revision: value.revision.rawValue.uuidString,
                state: value.state == .completed ? "completed" : "cancelled", facts: value.facts.count).emit()
            if request.mode == .commitAndWait { try wait(for: "finish", input: input) }
        case .holdTransaction, .uncommittedAndWait: try transaction(request, path: path, input: input)
        case .storageExperiment: throw TaskPersistenceError.invalidOccurrence
        }
    }

    private static func transaction(_ request: ProbeRequest, path: String, input: ProbeInput) throws {
        var configuration = Configuration()
        configuration.busyMode = .timeout(3)
        let connection = try DatabaseQueue(path: path, configuration: configuration)
        defer { try? connection.close() }
        try connection.write { db in
            let revision = request.mode == .holdTransaction ? request.expectedRevision : request.newRevision
            try db.execute(sql: "UPDATE occurrences SET revision = ? WHERE library = ? AND task = ? AND occurrence = ?",
                arguments: [revision.uuidString, request.library.uuidString, request.task.uuidString, request.occurrence.uuidString])
            guard db.changesCount == 1 else { throw TaskPersistenceError.missingObject }
            try ProbeEvent(event: "transactionReady", revision: revision.uuidString).emit()
            // 未提交探针故意停在真实 SQL 更新之后；不伪称它是完整业务提交或业务命令重放。
            try wait(for: "release", input: input)
        }
    }

    private static func wait(for expected: String, input: ProbeInput) throws {
        let line = try input.line()
        if line == "crash" {
            // 只对本探针自身触发 SIGKILL；父测试通过握手精确选择提交后或事务内的阶段。
            raise(SIGKILL)
            throw TaskPersistenceError.unavailable
        }
        guard line == expected else { throw TaskPersistenceError.invalidOccurrence }
    }

    private static func reportRuntime(_ path: String) throws {
        let connection = try DatabaseQueue(path: path)
        defer { try? connection.close() }
        try connection.read { db in
            try ProbeEvent(event: "runtime", sqliteVersion: String.fetchOne(db, sql: "SELECT sqlite_version()"),
                sourceID: String.fetchOne(db, sql: "SELECT sqlite_source_id()"),
                compileOptions: String.fetchAll(db, sql: "PRAGMA compile_options")).emit()
        }
    }
}
#else
@main
enum TaskStoreProcessProbe {
    static func main() { }
}
#endif

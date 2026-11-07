import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import LocalData

final class TaskStoreExamples {
    let root: URL
    var url: URL { root.appendingPathComponent("tasks.sqlite") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-LocalData-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func open(busyTimeout: TimeInterval = 3) throws -> TemporaryTaskStore {
        try TemporaryTaskStore(temporaryRoot: root, scope: DomainExamples.scope, busyTimeout: busyTimeout)
    }

    func sql(_ sql: String) throws {
        let connection = try DatabaseQueue(path: url.path)
        defer { try? connection.close() }
        try connection.write { try $0.execute(sql: sql) }
    }

    func seed(_ store: TemporaryTaskStore) throws -> TaskOccurrence {
        let definition = try DomainExamples.definition(allowsSkipping: true)
        let occurrence = try DomainExamples.occurrence(allowsSkipping: true)
        try store.createTask(definition, occurrence: occurrence)
        return occurrence
    }
}

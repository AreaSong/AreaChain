#if os(macOS)
import CoreContracts
import Darwin
import Domain
import Foundation
import XCTest

struct ProcessProbeInput: Encodable {
    let format = 1
    let root: String
    let library: UUID
    let task: UUID
    let occurrence: UUID
    let expectedRevision: UUID
    let newRevision: UUID
    let command: String
    let mode: String
    let busyMilliseconds: Int
    let factSeconds: Double = 500

    init(root: URL, original: TaskOccurrence, mode: String, command: String = "complete", busyMilliseconds: Int = 3_000) {
        self.root = root.path; library = original.reference.task.library.rawValue
        task = original.reference.task.object.rawValue; occurrence = original.reference.occurrence.rawValue
        expectedRevision = original.revision.rawValue; newRevision = DomainExamples.changedRevision.rawValue
        self.command = command; self.mode = mode; self.busyMilliseconds = busyMilliseconds
    }
}

struct ProcessStorageExperimentResult: Decodable {
    let engine: String
    let requested: Int
    let phase: String
    let status: String
    let completed: Int
    let failureCategory: String?
    let requestedBusyMilliseconds: Int
}

struct ProcessProbeEvent: Decodable {
    let event: String
    let pid: Int32?
    let category: String?
    let revision: String?
    let state: String?
    let facts: Int?
    let sqliteVersion: String?
    let sourceID: String?
    let compileOptions: [String]?
    let experiment: ProcessStorageExperimentResult?
}

enum ProcessProbeFailure: Error {
    case missingExecutable, timedOut, malformedOutput
    case exitedEarly(expected: String, observed: [String])
}

/// 每个实例只管理自己 launch 的 Process；管道与退出均有 deadline，不搜索进程名或旧构建目录。
final class TaskStoreProcessFixture: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let condition = NSCondition()
    private var pending = Data()
    private var events: [ProcessProbeEvent] = []
    private var malformed = false
    private var exited = false
    private var outputClosed = false

    convenience init(request: ProcessProbeInput) throws {
        try self.init(requestData: JSONEncoder().encode(request))
    }

    init(requestData: Data) throws {
        let folder = Bundle(for: TaskStoreProcessTests.self).bundleURL.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL
        let executable = folder.appendingPathComponent("TaskStoreProcessProbe").resolvingSymlinksInPath().standardizedFileURL
        guard executable.deletingLastPathComponent() == folder,
              FileManager.default.isExecutableFile(atPath: executable.path) else { throw ProcessProbeFailure.missingExecutable }
        process.executableURL = executable
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw ProcessProbeFailure.malformedOutput
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.consume(data)
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.condition.lock(); self.exited = true; self.condition.broadcast(); self.condition.unlock()
        }
        do {
            try process.run()
            try output.fileHandleForWriting.close(); try input.fileHandleForReading.close()
            var data = requestData; data.append(0x0A)
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch { cleanup(); throw error }
    }

    deinit { cleanup() }

    func send(_ line: String) throws { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }

    func event(_ name: String, timeout: TimeInterval = 10) throws -> ProcessProbeEvent {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock(); defer { condition.unlock() }
        while true {
            if let index = events.firstIndex(where: { $0.event == name }) { return events.remove(at: index) }
            if malformed { throw ProcessProbeFailure.malformedOutput }
            if exited && outputClosed {
                throw ProcessProbeFailure.exitedEarly(expected: name, observed: events.map { $0.event + ":" + ($0.category ?? "") })
            }
            guard condition.wait(until: deadline) else { throw ProcessProbeFailure.timedOut }
        }
    }

    func waitForExit(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock(); defer { condition.unlock() }
        while !exited {
            if !condition.wait(until: deadline) { return exited }
        }
        return true
    }

    func cleanup() {
        if process.isRunning {
            try? send("crash")
            if !waitForExit(timeout: 1) { process.terminate() }
            if !waitForExit(timeout: 2), process.isRunning {
                // 兜底仅使用本实例刚创建且仍运行的精确 PID，不读取/枚举其它进程。
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                _ = waitForExit(timeout: 2)
            }
        }
        output.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        try? input.fileHandleForWriting.close(); try? input.fileHandleForReading.close()
        try? output.fileHandleForReading.close(); try? output.fileHandleForWriting.close()
    }

    private func consume(_ data: Data) {
        condition.lock(); defer { condition.broadcast(); condition.unlock() }
        if data.isEmpty { outputClosed = true; return }
        pending.append(data)
        if pending.count > 131_072 { malformed = true; pending.removeAll(); return }
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending.prefix(upTo: newline)
            do { events.append(try JSONDecoder().decode(ProcessProbeEvent.self, from: line)) }
            catch { malformed = true }
            pending.removeSubrange(...newline)
        }
    }
}
#endif

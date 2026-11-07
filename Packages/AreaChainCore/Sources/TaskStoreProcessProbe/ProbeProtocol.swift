#if os(macOS)
import Darwin
import Foundation

enum ProbeInputFailure: Error { case timeout, closed, invalidLine }

final class ProbeInput {
    private var pending = Data()

    func line() throws -> String {
        let deadline = Date().addingTimeInterval(15)
        while true {
            if let newline = pending.firstIndex(of: 0x0A) {
                guard let line = String(data: pending.prefix(upTo: newline), encoding: .utf8) else { throw ProbeInputFailure.invalidLine }
                pending.removeSubrange(...newline)
                return line
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw ProbeInputFailure.timeout }
            var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, Int32(max(1, min(15_000, remaining * 1_000))))
            if result < 0 && errno == EINTR { continue }
            guard result > 0 else { throw ProbeInputFailure.timeout }
            // Foundation 的 read(upToCount:) 在握手管道保持开放时可能等到 EOF；poll 后单次 POSIX read 只取现有字节。
            var bytes = [UInt8](repeating: 0, count: 4_096)
            let count = bytes.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw ProbeInputFailure.closed }
            pending.append(contentsOf: bytes.prefix(count))
            guard pending.count <= 8_192 else { throw ProbeInputFailure.invalidLine }
        }
    }
}

struct ProbeRequest: Decodable {
    enum Mode: String, Decodable { case cas, holdTransaction, commitAndWait, uncommittedAndWait, storageExperiment }
    let format: Int
    let root: String
    let library: UUID
    let task: UUID
    let occurrence: UUID
    let expectedRevision: UUID
    let newRevision: UUID
    let command: String
    let mode: Mode
    let busyMilliseconds: Int
    let factSeconds: Double
    let experiment: StorageExperimentInput?
}

struct ProbeEvent: Encodable {
    let event: String
    var pid: Int32?
    var category: String?
    var revision: String?
    var state: String?
    var facts: Int?
    var sqliteVersion: String?
    var sourceID: String?
    var compileOptions: [String]?
    var experiment: StorageExperimentEvidence?

    func emit() throws {
        var data = try JSONEncoder().encode(self)
        data.append(0x0A)
        try FileHandle.standardOutput.write(contentsOf: data)
    }
}
#endif

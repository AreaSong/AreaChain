#if os(macOS)
import ApplicationCore
import Darwin
import Foundation
import LocalData

struct StorageExperimentReportedFailure: Error { }

enum StorageExperimentIssue: Error, Equatable {
    case invalidBusyMilliseconds, writerSettingsMismatch, casBusy, unexpectedCASOutcome
}

struct StorageExperimentWriterSettings: Encodable, Equatable {
    let observation = "ownedQueueReadOnlyValueSnapshot"
    let busyMilliseconds: Int
    let journal: String
    let synchronous: Int
    let foreignKeys: Bool

    init(_ actual: TemporaryConnectionSettings) {
        busyMilliseconds = actual.busyMilliseconds; journal = actual.journal
        synchronous = actual.synchronous; foreignKeys = actual.foreignKeys
    }
}

extension StorageExperiment {
    static func validateWriterSettings(_ actual: TemporaryConnectionSettings, input: StorageExperimentInput) throws {
        guard actual.busyMilliseconds == input.connectionBusyMilliseconds, actual.journal == input.journal.rawValue,
              actual.synchronous == 2, actual.foreignKeys else { throw StorageExperimentIssue.writerSettingsMismatch }
    }

    static func checkedWriterSettings(_ lease: ExperimentLease, input: StorageExperimentInput) throws -> StorageExperimentWriterSettings? {
        guard input.engine == .grdb else { return nil }
        guard let store = lease.grdbStore else { throw StorageExperimentIssue.writerSettingsMismatch }
        let actual = try store.readConnectionSettings()
        try validateWriterSettings(actual, input: input)
        return .init(actual)
    }

    static func failureEvent(_ evidence: StorageExperimentEvidence, error: Error) -> ProbeEvent {
        var failed = evidence
        failed.status = "failed"
        if let issue = error as? StorageExperimentIssue { failed.failureCategory = String(describing: issue) }
        else if let storage = error as? TaskPersistenceError { failed.failureCategory = String(describing: storage) }
        else { failed.failureCategory = "probeFailure" }
        return ProbeEvent(event: "experimentResult", pid: getpid(), experiment: failed)
    }
}
#endif

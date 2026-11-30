#if os(macOS)
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import LocalData

enum WorkspaceMixedExperiment {
    private struct Limited: Error {}

    static func run(_ input: StorageExperimentInput, root: URL, library: LibraryID, start: UInt64,
                    evidence: inout StorageExperimentEvidence) throws {
        let monitor = Monitor(root: root, since: start)
        do {
            let fingerprints = try generate(input, library: library, monitor: monitor, evidence: &evidence)
            let lease = try open(input, library: library, monitor: monitor, evidence: &evidence)
            defer { try? lease.close() }
            guard let store = lease.grdbStore else { throw TaskPersistenceError.invalidOccurrence }
            try seed(store, fingerprints: fingerprints, library: library, monitor: monitor, evidence: &evidence)
            try read(store, input: input, library: library, monitor: monitor, evidence: &evidence)
            let edited = try edit(store, library: library, monitor: monitor, evidence: &evidence)
            evidence.recordWriteAudits = store.recordWriteAuditCounts
            evidence.taskCreationAudits = store.taskCreationAuditCounts
            try lease.close()
            try reopen(input, edited: edited, library: library, monitor: monitor, evidence: &evidence)
            if evidence.searchCoverage == "partial" {
                evidence.status = "limited"
                evidence.limitReason = "searchCandidateBudget"
            } else { evidence.status = "passed" }
            evidence.phase = "complete"
        } catch is Limited {}
        try StorageExperiment.emit("experimentResult", evidence: evidence)
    }

    private static func generate(_ input: StorageExperimentInput, library: LibraryID, monitor: Monitor,
                                 evidence: inout StorageExperimentEvidence) throws -> [StorageCorpusFingerprint] {
        try monitor.phase("mixedGenerateAndEncodeInput", evidence: &evidence) { report in
            var fingerprints: [StorageCorpusFingerprint] = [], digest = StorageCorpusDigest()
            fingerprints.reserveCapacity(input.scale)
            let began = StorageExperiment.now()
            for index in 0..<input.scale {
                let fingerprint = try autoreleasepool {
                    try WorkspaceMixedCorpus.item(index, library: library).fingerprint()
                }
                fingerprints.append(fingerprint); digest.append(fingerprint)
                report.payloadBytes += fingerprint.encodedBytes
                report.generated += 1
                if index % 100 == 99 {
                    try monitor.check(&report)
                    if StorageExperiment.elapsed(began) > 30 {
                        report.status = "limited"; report.limitReason = "generation30sSoft"; throw Limited()
                    }
                }
            }
            report.generatedFingerprint = digest.hex
            report.seconds = [StorageExperiment.elapsed(began)]
            return fingerprints
        }
    }

    private static func open(_ input: StorageExperimentInput, library: LibraryID, monitor: Monitor,
                             evidence: inout StorageExperimentEvidence) throws -> ExperimentLease {
        try monitor.phase("initialConstructorNewStore", evidence: &evidence) { report in
            let began = StorageExperiment.now()
            let lease = try StorageExperiment.open(input, root: monitor.root, library: library)
            do {
                StorageExperiment.sample(StorageExperiment.elapsed(began), evidence: &report)
                report.actualWriterSettings = try StorageExperiment.checkedWriterSettings(lease, input: input)
                report.writerSettingsApplicability = "observed"
                try StorageExperiment.observeRuntime(input, root: monitor.root, evidence: &report)
                return lease
            } catch { try? lease.close(); throw error }
        }
    }

    private static func seed(_ store: TemporaryTaskStore, fingerprints: [StorageCorpusFingerprint], library: LibraryID,
                             monitor: Monitor, evidence: inout StorageExperimentEvidence) throws {
        try monitor.phase("mixedSeedViaRealPorts", evidence: &evidence) { report in
            var digest = StorageCorpusDigest()
            let began = StorageExperiment.now()
            for index in fingerprints.indices {
                try autoreleasepool {
                    let regenerate = StorageExperiment.now()
                    let item = try WorkspaceMixedCorpus.item(index, library: library)
                    let fingerprint = try item.fingerprint()
                    guard fingerprint.matches(fingerprints[index]) else { throw TaskPersistenceError.corruptRecord }
                    report.seedRegenerationSeconds += StorageExperiment.elapsed(regenerate)
                    if let bytes = item.asset {
                        let began = StorageExperiment.now()
                        _ = try item.create.stageAsset(bytes, in: store)
                        let seconds = StorageExperiment.elapsed(began)
                        report.seedAssetStageSeconds = (report.seedAssetStageSeconds ?? 0) + seconds
                        report.seedAPICalls += 1
                        try monitor.checkWrite(seconds, evidence: &report)
                    }
                    let writing = StorageExperiment.now()
                    try item.create.apply(to: store)
                    let seconds = StorageExperiment.elapsed(writing)
                    report.seedCommitSeconds = (report.seedCommitSeconds ?? 0) + seconds
                    recordCreation(item.kind, report: &report)
                    report.seedAPICalls += 1
                    report.seededPayloadBytes += fingerprint.encodedBytes
                    report.recordWriteAudits = store.recordWriteAuditCounts
                    report.taskCreationAudits = store.taskCreationAuditCounts
                    // 高档若停在下一次写入，最后完成数量来自已核回执。
                    try StorageExperiment.emit("seedProgress", evidence: report)
                    try monitor.checkWrite(seconds, evidence: &report)
                    if let followup = item.followup {
                        let began = StorageExperiment.now()
                        try followup.apply(to: store)
                        let seconds = StorageExperiment.elapsed(began)
                        report.seedCommitSeconds = (report.seedCommitSeconds ?? 0) + seconds
                        report.seedAPICalls += 1
                        if index % 100 != 96 { report.recycled = (report.recycled ?? 0) + 1 }
                        report.recordWriteAudits = store.recordWriteAuditCounts
                        report.taskCreationAudits = store.taskCreationAuditCounts
                        try StorageExperiment.emit("seedProgress", evidence: report)
                        try monitor.checkWrite(seconds, evidence: &report)
                    }
                    digest.append(fingerprint)
                }
            }
            report.seededFingerprint = digest.hex
            guard report.seededFingerprint == report.generatedFingerprint, report.seededPayloadBytes == report.payloadBytes else {
                throw TaskPersistenceError.corruptRecord
            }
            let elapsed = StorageExperiment.elapsed(began)
            report.seconds = [elapsed]
            report.seedWallExcludingRegenerationEstimate = max(0, elapsed - report.seedRegenerationSeconds)
        }
    }

    private static func recordCreation(_ kind: ContentSearchObjectKind, report: inout StorageExperimentEvidence) {
        report.completed += 1
        switch kind {
        case .task: report.tasks += 1; report.occurrences += 1; report.documents += 1
        case .record: report.records += 1; report.documents += 1
        case .resource: report.resources = (report.resources ?? 0) + 1
        case .bookmark: report.bookmarks = (report.bookmarks ?? 0) + 1
        case .collection: report.collections = (report.collections ?? 0) + 1
        case .tag: report.tags = (report.tags ?? 0) + 1
        }
        report.blocks = 6 * report.documents; report.tables = report.documents
        report.cells = 4 * report.documents; report.references = 2 * report.documents
    }

    struct Monitor {
        let root: URL
        let since: UInt64

        func phase<T>(_ name: String, evidence: inout StorageExperimentEvidence, _ body: (inout StorageExperimentEvidence) throws -> T) throws -> T {
            evidence.phase = name
            evidence.seconds = []
            try StorageExperiment.emit("operationStarted", evidence: evidence)
            let result = try body(&evidence)
            try check(&evidence)
            try StorageExperiment.emit("operationFinished", evidence: evidence)
            return result
        }

        func measure<T>(_ name: String, count: Int = 1, evidence: inout StorageExperimentEvidence, _ operation: () throws -> T) throws -> [T] {
            try phase(name, evidence: &evidence) { report in
                var result: [T] = []
                for _ in 0..<count {
                    result.append(try sample(evidence: &report, operation))
                }
                return result
            }
        }

        func sample<T>(evidence: inout StorageExperimentEvidence, _ operation: () throws -> T) throws -> T {
            let began = StorageExperiment.now()
            let value = try autoreleasepool(invoking: operation)
            let seconds = StorageExperiment.elapsed(began)
            StorageExperiment.sample(seconds, evidence: &evidence)
            try check(&evidence)
            return value
        }

        func checkWrite(_ seconds: Double, evidence: inout StorageExperimentEvidence) throws {
            if seconds > 30 { evidence.status = "limited"; evidence.limitReason = "seedItem30sSoft" }
            try check(&evidence)
        }

        func check(_ evidence: inout StorageExperimentEvidence) throws {
            if try StorageExperiment.limited(root, start: since, evidence: &evidence) { throw Limited() }
        }
    }
}
#endif

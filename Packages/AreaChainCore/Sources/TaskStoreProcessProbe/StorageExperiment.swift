#if os(macOS)
import ApplicationCore
import CoreContracts
import CoreDataCandidate
import Darwin
import Dispatch
import Domain
import Foundation
import LocalData
import GRDB

struct StorageExperimentEvidence: Encodable {
    let engine: String
    let requested: Int
    let requestedJournal: String
    let requestedBuild: String
    let requestedBusyMilliseconds: Int
    var scenario: String?
    var writerSettingsApplicability: String
    var actualWriterSettings: StorageExperimentWriterSettings?
    var secondWriterSettings: StorageExperimentWriterSettings?
    var casSavedCount: Int?
    var casRejectedCategories: [String]?
    var failureCategory: String?
    let actualBuild = StorageExperimentInput.Build.actual.rawValue
    var actualJournal: String?
    var runtime: StorageExperimentRuntime?
    let recordAdapterContract = "GRDBSchema4Aggregate/CoreDataSchema2DocumentOnly"
    let corpusStrategy = "indexRegeneratedTwoPassV1"
    let fingerprintEncoding = "sharedCodecJSONSortedKeysSHA256NotRawStorageBytes"
    var generated = 0
    var generatedFingerprint: String?
    var seededFingerprint: String?
    var seededPayloadBytes = 0
    var seedRegenerationSeconds = 0.0
    var seedWallExcludingRegenerationEstimate = 0.0
    var completed = 0
    var tasks = 0
    var records = 0
    var occurrences = 0
    var documents = 0
    var blocks = 0
    var tables = 0
    var cells = 0
    var references = 0
    var seedAPICalls = 0
    var recordWriteAudits: AggregateWriteAuditCounts?
    var taskCreationAudits: AggregateWriteAuditCounts?
    var payloadBytes = 0
    var diskBytes: Int64 = 0
    var phase = "start"
    var seconds: [Double] = []
    var status = "running"
    var limitReason: String?
    var peakResidentBytes: Int64 = 0
    var userCPUSeconds: Double?
    var systemCPUSeconds: Double?
    var resources: Int?
    var bookmarks: Int?
    var collections: Int?
    var tags: Int?
    var recycled: Int?
    var documentVersions: Int?
    var requests: Int?
    var effects: Int?
    var databaseBytes: Int64?
    var walBytes: Int64?
    var resourceBytes: Int64?
    var resourceVersions: Int?
    var seedAssetStageSeconds: Double?
    var seedCommitSeconds: Double?
    var searchCoverage: String?
    var searchScannedObjects: Int?
}

struct ExperimentLease: Sendable {
    let tasks: any TaskPersistencePort
    let documents: any DocumentPersistencePort
    let close: @Sendable () throws -> Void
    let grdbStore: TemporaryTaskStore?
}

enum StorageExperiment {
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func elapsed(_ start: UInt64) -> Double { Double(now() - start) / 1_000_000_000 }

    static func run(_ input: StorageExperimentInput, root: URL, library: LibraryID, busyMilliseconds: Int) throws {
        var evidence = StorageExperimentEvidence(engine: input.engine.rawValue, requested: input.scale,
            requestedJournal: input.journal.rawValue, requestedBuild: input.build.rawValue, requestedBusyMilliseconds: busyMilliseconds,
            scenario: input.scenario?.rawValue, writerSettingsApplicability: input.engine == .grdb ? "pending" : "notApplicable")
        do {
            let bound = try input.bindingBusyMilliseconds(busyMilliseconds)
            try bound.validate()
            let start = now()
            try emit("experimentStarted", evidence: evidence)
            if bound.scenario == .workspaceMixed {
                try WorkspaceMixedExperiment.run(bound, root: root, library: library, start: start, evidence: &evidence)
            } else { try execute(bound, root: root, library: library, start: start, evidence: &evidence) }
        } catch {
            try failureEvent(evidence, error: error).emit()
            throw StorageExperimentReportedFailure()
        }
    }

    private static func execute(_ input: StorageExperimentInput, root: URL, library: LibraryID, start: UInt64,
                                evidence: inout StorageExperimentEvidence) throws {
        guard let corpus = try generate(input, root: root, library: library, start: start, evidence: &evidence) else { return }
        evidence.phase = "initialConstructorNewStore"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let opening = now()
        let store = try autoreleasepool { try open(input, root: root, library: library) }
        defer { try? store.close() }
        sample(elapsed(opening), evidence: &evidence)
        evidence.actualWriterSettings = try checkedWriterSettings(store, input: input)
        evidence.writerSettingsApplicability = input.engine == .grdb ? "observed" : "notApplicable"
        try observeRuntime(input, root: root, evidence: &evidence)
        try emit("operationFinished", evidence: evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        guard try seed(input, corpus: corpus, store: store, root: root, evidence: &evidence) else { return }
        let target = try StorageExperimentCorpus.item(1, library: library)
        let first = try StorageExperimentCorpus.item(0, library: library)
        try measureReads(store, target: target, task: first, input: input, evidence: &evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        let updated = try measureUpdates(store, target: target.document, input: input, evidence: &evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        let final = try measureStaleAndCAS(store, current: updated, input: input, root: root, library: library, evidence: &evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        try store.close()
        evidence.phase = "reopenConstructorOnlyOSCacheRetained"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let sample = now()
            let reopened = try autoreleasepool { try open(input, root: root, library: library) }
            self.sample(elapsed(sample), evidence: &evidence)
            do {
                try autoreleasepool {
                    _ = try checkedWriterSettings(reopened, input: input)
                    guard try reopened.documents.readDocument(final.owner) == final else { throw TaskPersistenceError.corruptRecord }
                }
            } catch { try? reopened.close(); throw error }
            try reopened.close(); try emit("operationFinished", evidence: evidence)
            if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        }
        try emit("operationFinished", evidence: evidence)
        _ = try limited(root, start: start, evidence: &evidence)
        if evidence.status == "running" { evidence.status = "passed" }
        evidence.phase = "complete"; try emit("experimentResult", evidence: evidence)
    }

    private static func measureUpdates(_ store: ExperimentLease, target: ContentDocument, input: StorageExperimentInput,
                                       evidence: inout StorageExperimentEvidence) throws -> ContentDocument {
        var current = target
        evidence.phase = "changedDocumentViaRealPort"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        for index in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let revision = ContentRevision(rawValue: StorageExperimentCorpus.id(80 + index))
            let text = try target.text(at: .init(owner: target.owner.object, position: .block(.init(rawValue: StorageExperimentCorpus.id(30)))))
            let edit = DocumentEdit.replaceText(.init(rawValue: StorageExperimentCorpus.id(30)), text + "\nedit=\(index)")
            let proposal = try recordProposal(target.owner, index: index)
            let sample = now()
            let result = try autoreleasepool {
                try store.applyCorpusDocument([edit], context: .init(owner: target.owner,
                    expectedRevision: current.revision, newRevision: revision), proposal: proposal)
            }
            self.sample(elapsed(sample), evidence: &evidence)
            guard case .changed(let changed) = result, changed.document.revision == revision else { throw TaskPersistenceError.corruptRecord }
            current = changed.document
            try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return current }
        }
        try emit("operationFinished", evidence: evidence)
        evidence.phase = "noChangeViaRealPort"; evidence.seconds = []
        for index in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let proposal = try recordProposal(current.owner, index: index)
            let sample = now()
            try autoreleasepool {
                guard try store.applyCorpusDocument([], context: .init(owner: current.owner,
                    expectedRevision: current.revision, newRevision: current.revision), proposal: proposal) == .noChange(current) else {
                    throw TaskPersistenceError.corruptRecord
                }
            }
            self.sample(elapsed(sample), evidence: &evidence)
            try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return current }
        }
        try emit("operationFinished", evidence: evidence)
        return current
    }

    static func open(_ input: StorageExperimentInput, root: URL, library: LibraryID) throws -> ExperimentLease {
        switch input.engine {
        case .grdb:
            guard let busy = input.connectionBusyMilliseconds else { throw StorageExperimentIssue.invalidBusyMilliseconds }
            let store = try TemporaryTaskStore(temporaryRoot: root, scope: .init(library: library),
                busyTimeout: Double(busy) / 1_000, journal: input.journal == .wal ? .wal : .rollbackDelete)
            return .init(tasks: store, documents: store, close: { try store.close() }, grdbStore: store)
        case .coreData:
            guard input.journal == .wal else { throw TaskPersistenceError.invalidOccurrence }
            let store = try TemporaryCoreDataTaskStore(temporaryRoot: root, scope: .init(library: library))
            return .init(tasks: store, documents: store, close: { try store.close() }, grdbStore: nil)
        }
    }

    static func limited(_ root: URL, start: UInt64, evidence: inout StorageExperimentEvidence) throws -> Bool {
        try autoreleasepool {
            var bytes: Int64 = 0, database: Int64 = 0, wal: Int64 = 0, resources: Int64 = 0
            let mixedRoot = evidence.scenario == "workspaceMixed" ? root.resolvingSymlinksInPath().path + "/" : nil
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            while let url = enumerator?.nextObject() as? URL {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isSymbolicLink != true else { throw TaskPersistenceError.invalidLocation }
                if values.isRegularFile == true {
                    let size = Int64(values.fileSize ?? 0)
                    bytes += size
                    if let mixedRoot {
                        let physical = url.resolvingSymlinksInPath().path
                        guard physical.hasPrefix(mixedRoot) else { throw TaskPersistenceError.invalidLocation }
                        let path = physical.dropFirst(mixedRoot.count)
                        if path == "tasks.sqlite" { database += size }
                        else if path == "tasks.sqlite-wal" { wal += size }
                        else if path.hasPrefix("tasks.sqlite.resources/") { resources += size }
                    }
                }
            }
            evidence.diskBytes = bytes
            var usage = rusage(); _ = getrusage(RUSAGE_SELF, &usage); evidence.peakResidentBytes = Int64(usage.ru_maxrss)
            if evidence.scenario == "workspaceMixed" {
                evidence.databaseBytes = database; evidence.walBytes = wal; evidence.resourceBytes = resources
                evidence.userCPUSeconds = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
                evidence.systemCPUSeconds = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
            }
            let free = (try FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            if elapsed(start) > 180 { evidence.limitReason = "elapsed180sSoft" }
            if evidence.diskBytes > 2_147_483_648 { evidence.limitReason = "temporary2GiB" }
            if free < 8_589_934_592 { evidence.limitReason = "reserve8GiB" }
            if evidence.limitReason != nil { evidence.status = "limited"; return true }
            return false
        }
    }

    static func sample(_ seconds: Double, evidence: inout StorageExperimentEvidence) {
        evidence.seconds.append(seconds)
        if seconds > 30 { evidence.status = "limited"; evidence.limitReason = "operation30sSoft" }
    }

    static func finishIfLimited(_ root: URL, start: UInt64, evidence: inout StorageExperimentEvidence) throws -> Bool {
        if try limited(root, start: start, evidence: &evidence) { try emit("experimentResult", evidence: evidence); return true }
        return false
    }

    static func emit(_ name: String, evidence: StorageExperimentEvidence) throws {
        try autoreleasepool {
            var snapshot = evidence
            if name != "experimentResult" && !(name == "operationFinished" && evidence.phase == "initialConstructorNewStore") {
                snapshot.runtime = nil
            }
            try ProbeEvent(event: name, pid: getpid(), experiment: snapshot).emit()
        }
    }
}
#endif
